// Extended native node:stream (addAbortSignal, compose, duplexPair, destroy, HWM) and node:readline ANSI helpers.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Class = _zls.Class;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const Microtasks = _zls.Microtasks;
const NodeChildProcess = _zls.NodeChildProcess;
const NodeNet = _zls.NodeNet;
const NodeStream = _zls.NodeStream;
const NodeStreamObj = _zls.NodeStreamObj;
const NodeStreamOps = _zls.NodeStreamOps;
const NumberBuiltin = _zls.NumberBuiltin;
const RtHelpers = _zls.RtHelpers;
const StreamPipeline = _zls.StreamPipeline;
const StreamRuntime = _zls.StreamRuntime;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const NodeStreamExtra = struct {
    const PairSide = struct { col: *Collection, obj: *NodeStreamObj };
    const PairSlot = struct { id: u64, sides: [2]?PairSide };

    var default_hwm_bytes: usize = 16384;
    var default_hwm_obj: usize = 16;
    var next_pair_id: u64 = 1;
    var pairs: std.ArrayList(PairSlot) = .empty;

    fn getDefaultHighWaterMark(args: []const V) V {
        defer Builtins.release(args);
        return Builtins.size(if (Builtins.arg(args, 0).truthy()) default_hwm_obj else default_hwm_bytes);
    }
    fn setDefaultHighWaterMark(args: []const V) V {
        defer Builtins.release(args);
        const obj_mode = Builtins.arg(args, 0).truthy();
        const val = Builtins.arg(args, 1);
        if (!val.isNum() or !std.math.isFinite(val.asNum()) or val.asNum() < 0.0 or @trunc(val.asNum()) != val.asNum()) {
            return RtHelpers.throwCodeError("RangeError", "ERR_INVALID_ARG_VALUE", "The argument 'value' must be a non-negative integer");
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
                    const abort_err = NodeStream.makeCodeError("AbortError", "ABORT_ERR", "The operation was aborted");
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
        const reason = reason_v orelse RtHelpers.makeDomError("AbortError", "The operation was aborted", 20);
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
            return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"signal\" argument must be an instance of AbortSignal");
        }
        const stream_v = Builtins.arg(args, 1);
        if (!stream_v.isCol() or stream_v.asCol().kind != .node_stream) {
            return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"stream\" argument must be a stream");
        }
        const sig_col = sig_v.asCol();
        const sig = sig_col.data.abort_signal.?;
        const stream_col = stream_v.asCol();
        const ns = stream_col.data.node_stream.?;
        if (sig.aborted) {
            const reason = if (!sig.reason.isUndef()) sig.reason.read() else RtHelpers.makeDomError("AbortError", "The operation was aborted", 20);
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
        _ = NodeStreamOps.writeChunk(first_col, chunk, enc, if (cb.isCall()) cb else null);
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
            const err = if (ev.isUndef() or ev.isNil()) Flow.makeNamedError("Error", str("Stream error")) else ev.read();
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
                for (inner_v.asCol().items) |sv| NodeStream.destroyInternal(sv.asCol(), .undef);
            }
        }
        return .undef;
    }

    fn validateComposeList(list: []const V) bool {
        if (list.len == 0) {
            _ = RtHelpers.throwCodeError("TypeError", "ERR_MISSING_ARGS", "The \"streams\" argument must be specified");
            return false;
        }
        for (list, 0..) |sv, idx| {
            if (!sv.isCol() or sv.asCol().kind != .node_stream) {
                _ = RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "compose arguments must be streams");
                return false;
            }
            const ns = sv.asCol().data.node_stream.?;
            if (idx + 1 < list.len and !ns.isReadable()) {
                _ = RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "compose source stream must be readable");
                return false;
            }
            if (idx > 0 and !ns.isWritable()) {
                _ = RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "compose destination stream must be writable");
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
            if (last_s.readable_ended) _ = NodeStream.pushInternal(outer.asCol(), .nil, .undef);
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

    fn findPairIdx(pair_id: u64) ?usize {
        for (pairs.items, 0..) |slot, i| if (slot.id == pair_id) return i;
        return null;
    }
    fn dropEmptyPair(idx: usize) void {
        if (pairs.items[idx].sides[0] != null or pairs.items[idx].sides[1] != null) return;
        _ = pairs.swapRemove(idx);
        if (pairs.items.len == 0) {
            pairs.deinit(allocator);
            pairs = .empty;
        }
    }
    fn isLivePairStream(obj: *NodeStreamObj, pair_id: u64, is_a: bool) bool {
        if (std.mem.indexOfScalar(*NodeStreamObj, StreamRuntime.all_streams.items, obj) == null) return false;
        if (!obj.write_hook.isCall() or obj.write_hook.asCall().code != &pairWriteHook) return false;
        const env = obj.write_hook.asCall().env orelse return false;
        return env.items.len >= 2 and env.items[0].isNum() and env.items[0].asNum() == @as(f64, @floatFromInt(pair_id)) and env.items[1].isBool() and env.items[1].asBool() == is_a;
    }
    fn findLivePeer(pair_id: u64, is_a: bool) ?*Collection {
        const idx = findPairIdx(pair_id) orelse return null;
        const peer_i: usize = if (is_a) 1 else 0;
        const peer = pairs.items[idx].sides[peer_i] orelse return null;
        if (!isLivePairStream(peer.obj, pair_id, !is_a)) {
            pairs.items[idx].sides[peer_i] = null;
            dropEmptyPair(idx);
            return null;
        }
        return peer.col;
    }
    fn pairWriteHook(frame: Frame) V {
        defer Builtins.release(frame.args);
        const cb = Builtins.arg(frame.args, 2);
        if (findLivePeer(@intFromFloat(frame.env[0].asNum()), frame.env[1].asBool())) |peer_col| {
            const peer = peer_col.data.node_stream.?;
            if (!peer.destroyed and !peer.push_eof and !peer.end_emitted) {
                _ = NodeStream.pushInternal(peer_col, Builtins.arg(frame.args, 0), .undef);
                if (pending != null) {
                    const err = Flow.caught();
                    if (cb.isCall()) cb.asCall().call(&.{err}).drop() else err.drop();
                    return .undef;
                }
            }
        }
        if (cb.isCall()) cb.asCall().call(&.{}).drop();
        return .undef;
    }
    fn pairFinalHook(frame: Frame) V {
        defer Builtins.release(frame.args);
        const cb = Builtins.arg(frame.args, 0);
        if (findLivePeer(@intFromFloat(frame.env[0].asNum()), frame.env[1].asBool())) |peer_col| {
            const peer = peer_col.data.node_stream.?;
            if (!peer.destroyed and !peer.push_eof and !peer.end_emitted) _ = NodeStream.pushInternal(peer_col, .nil, .undef);
        }
        if (cb.isCall()) cb.asCall().call(&.{}).drop();
        return .undef;
    }
    fn pairCloseHook(frame: Frame) V {
        defer Builtins.release(frame.args);
        const idx = findPairIdx(@intFromFloat(frame.env[0].asNum())) orelse return .undef;
        const side_i: usize = if (frame.env[1].asBool()) 0 else 1;
        pairs.items[idx].sides[side_i] = null;
        dropEmptyPair(idx);
        return .undef;
    }
    fn wirePairSide(col: *Collection, pair_id: u64, is_a: bool) void {
        const s = col.data.node_stream.?;
        const id_v = num(@floatFromInt(pair_id));
        s.write_hook.replace(Callable.make(pairWriteHook, 3, 0, &.{ id_v, boolean(is_a) }));
        s.final_hook.replace(Callable.make(pairFinalHook, 1, 0, &.{ id_v, boolean(is_a) }));
        const on_close = Callable.make(pairCloseHook, 0, 0, &.{ id_v, boolean(is_a) });
        defer on_close.drop();
        s.addListener("close", on_close, true);
    }
    fn duplexPair(args: []const V) V {
        if (!use_arc) fail("node:stream requires ARC");
        defer Builtins.release(args);
        const opt = Builtins.arg(args, 0);
        const v1 = NodeStream.create(.duplex, &.{opt.read()});
        if (pending != null) {
            v1.drop();
            return .undef;
        }
        const v2 = NodeStream.create(.duplex, &.{opt.read()});
        if (pending != null) {
            v1.drop();
            v2.drop();
            return .undef;
        }
        const pair_id = next_pair_id;
        next_pair_id += 1;
        const sides = [2]?PairSide{
            .{ .col = v1.asCol(), .obj = v1.asCol().data.node_stream.? },
            .{ .col = v2.asCol(), .obj = v2.asCol().data.node_stream.? },
        };
        pairs.append(allocator, .{ .id = pair_id, .sides = sides }) catch @panic("out of memory");
        wirePairSide(v1.asCol(), pair_id, true);
        wirePairSide(v2.asCol(), pair_id, false);
        return Collection.make(true, &.{ v1, v2 });
    }
};

pub const NodeReadlineExtra = struct {
    fn scheduleCb(cb_v: V) void {
        if (!cb_v.isCall()) return;
        if (use_arc) Microtasks.enqueue(.{ .callback = cb_v.read() }) else cb_v.asCall().call(&.{}).drop();
    }

    fn writeToObject(col: *Collection, text_v: V) void {
        if (col.lookup("write")) |sl| if (sl.*.isCall()) {
            const fn_v = sl.read();
            defer fn_v.drop();
            NodeStream.callHook(fn_v.asCall(), col, &.{text_v.read()}).drop();
            return;
        };
        var cursor = col.class_id;
        while (cursor) |slot| : (cursor = Class.table[slot].parent) {
            if (Class.find(slot, .method, "write")) |m| {
                m.code(.{ .receiver = .{ .collection = col }, .args = &.{text_v.read()} }).drop();
                return;
            }
        }
    }

    fn writeAnsi(stream_v: V, bytes: []const u8, cb_v: V) V {
        if (stream_v.isNil() or stream_v.isUndef()) {
            scheduleCb(cb_v);
            return boolean(false);
        }
        if (bytes.len > 0 and stream_v.isCol()) {
            const text_v = RtHelpers.makeStr(bytes);
            defer text_v.drop();
            switch (stream_v.asCol().kind) {
                .node_stream => _ = NodeStreamOps.writeChunk(stream_v.asCol(), text_v, .undef, null),
                .net_socket => if (comptime feat.net) NodeNet.socketMethod("write", stream_v, &.{text_v}).drop(),
                .child_stream => if (comptime feat.child_proc) NodeChildProcess.streamMethod("write", stream_v, &.{text_v}).drop(),
                .object => writeToObject(stream_v.asCol(), text_v),
                else => {},
            }
            if (pending != null) return .undef;
        }
        scheduleCb(cb_v);
        return boolean(true);
    }

    fn clearLine(args: []const V) V {
        defer Builtins.release(args);
        const stream_v = Builtins.arg(args, 0);
        const dir_v = Builtins.arg(args, 1);
        const cb_v = Builtins.arg(args, 2);
        const dir = if (dir_v.isUndef() or dir_v.isNil()) @as(f64, 0.0) else NumberBuiltin.toNumber(dir_v);
        const seq: []const u8 = if (dir < 0.0) "\x1b[1K" else if (dir > 0.0) "\x1b[0K" else "\x1b[2K";
        return writeAnsi(stream_v, seq, cb_v);
    }

    fn clearScreenDown(args: []const V) V {
        defer Builtins.release(args);
        return writeAnsi(Builtins.arg(args, 0), "\x1b[0J", Builtins.arg(args, 1));
    }

    fn cursorTo(args: []const V) V {
        defer Builtins.release(args);
        const stream_v = Builtins.arg(args, 0);
        const x_v = Builtins.arg(args, 1);
        const a2 = Builtins.arg(args, 2);
        const a3 = Builtins.arg(args, 3);
        const cb_early: V = if (a2.isCall()) a2 else a3;
        if (stream_v.isNil() or stream_v.isUndef()) {
            scheduleCb(cb_early);
            return boolean(false);
        }
        if (!x_v.isNum()) {
            return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"x\" argument must be of type number");
        }
        if (!std.math.isFinite(x_v.asNum())) {
            return RtHelpers.throwCodeError("RangeError", "ERR_INVALID_ARG_VALUE", "The argument 'x' must be a finite number");
        }
        const x_pos: i64 = @intFromFloat(@max(@min(@trunc(x_v.asNum()), 2147483647.0), 0.0));
        var y_opt: ?i64 = null;
        var cb_v: V = a3;
        if (a2.isCall()) {
            cb_v = a2;
        } else if (!a2.isUndef() and !a2.isNil()) {
            if (!a2.isNum()) {
                return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"y\" argument must be of type number");
            }
            if (!std.math.isFinite(a2.asNum())) {
                return RtHelpers.throwCodeError("RangeError", "ERR_INVALID_ARG_VALUE", "The argument 'y' must be a finite number");
            }
            y_opt = @intFromFloat(@max(@min(@trunc(a2.asNum()), 2147483647.0), 0.0));
        }
        var buf: [64]u8 = undefined;
        const seq = if (y_opt) |y_pos|
            std.fmt.bufPrint(&buf, "\x1b[{d};{d}H", .{ y_pos + 1, x_pos + 1 }) catch unreachable
        else
            std.fmt.bufPrint(&buf, "\x1b[{d}G", .{x_pos + 1}) catch unreachable;
        return writeAnsi(stream_v, seq, cb_v);
    }

    fn toDelta(v: V) i64 {
        if (v.isUndef() or v.isNil()) return 0;
        const n = NumberBuiltin.toNumber(v);
        if (!std.math.isFinite(n)) return 0;
        const clamped = @max(@min(@trunc(n), 2147483647.0), -2147483647.0);
        return @intFromFloat(clamped);
    }

    fn moveCursor(args: []const V) V {
        defer Builtins.release(args);
        const stream_v = Builtins.arg(args, 0);
        const dx = toDelta(Builtins.arg(args, 1));
        const dy = toDelta(Builtins.arg(args, 2));
        const cb_v = Builtins.arg(args, 3);
        if (stream_v.isNil() or stream_v.isUndef()) {
            scheduleCb(cb_v);
            return boolean(false);
        }
        var buf: [64]u8 = undefined;
        var pos: usize = 0;
        if (dx > 0) {
            const p = std.fmt.bufPrint(buf[pos..], "\x1b[{d}C", .{dx}) catch unreachable;
            pos += p.len;
        } else if (dx < 0) {
            const p = std.fmt.bufPrint(buf[pos..], "\x1b[{d}D", .{-dx}) catch unreachable;
            pos += p.len;
        }
        if (dy > 0) {
            const p = std.fmt.bufPrint(buf[pos..], "\x1b[{d}B", .{dy}) catch unreachable;
            pos += p.len;
        } else if (dy < 0) {
            const p = std.fmt.bufPrint(buf[pos..], "\x1b[{d}A", .{-dy}) catch unreachable;
            pos += p.len;
        }
        return writeAnsi(stream_v, buf[0..pos], cb_v);
    }

    fn emitKeypressEvents(args: []const V) V {
        defer Builtins.release(args);
        return .undef;
    }
};
