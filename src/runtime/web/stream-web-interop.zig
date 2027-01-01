// Interop between Node.js streams, async iterables, and WHATWG Web Streams.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const AsyncIterOps = _zls.AsyncIterOps;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const NodeStream = _zls.NodeStream;
const NodeStreamObj = _zls.NodeStreamObj;
const NodeStreamOps = _zls.NodeStreamOps;
const PromiseBuiltin = _zls.PromiseBuiltin;
const RtHelpers = _zls.RtHelpers;
const StreamFromWeb = _zls.StreamFromWeb;
const StreamRuntime = _zls.StreamRuntime;
const SymbolRuntime = _zls.SymbolRuntime;
const V = _zls.V;
const WebStreamOps = _zls.WebStreamOps;
const WebStreams = _zls.WebStreams;
const boolean = _zls.boolean;
const fail = _zls.fail;
const str = _zls.str;
const std = _zls.std;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const StreamWebInterop = struct {
    const readableFromWeb = StreamFromWeb.readableFromWeb;
    const wFromWebOk = StreamFromWeb.wFromWebOk;
    const wFromWebErr = StreamFromWeb.wFromWebErr;
    const wFromWebWrite = StreamFromWeb.wFromWebWrite;
    const wFromWebFinal = StreamFromWeb.wFromWebFinal;
    const wFromWebClose = StreamFromWeb.wFromWebClose;
    const addListener = StreamFromWeb.addListener;
    const isWebKind = StreamFromWeb.isWebKind;
    const isNodeRole = StreamFromWeb.isNodeRole;
    const openWebWritable = StreamFromWeb.openWebWritable;
    const writableFromWeb = StreamFromWeb.writableFromWeb;
    const duplexFromWeb = StreamFromWeb.duplexFromWeb;
    const bridgeNodePair = StreamFromWeb.bridgeNodePair;
    const duplexFromPairObj = StreamFromWeb.duplexFromPairObj;
    const makeReadOnlyDuplex = StreamFromWeb.makeReadOnlyDuplex;
    const duplexFrom = StreamFromWeb.duplexFrom;

    fn isAsyncIterable(v: V) bool {
        if (!v.isCol()) return false;
        const c = v.asCol();
        if (comptime feat.async_rt) {
            if (c.kind == .async_frame and c.data.async_frame.?.gen_mode == .async_gen) {
                return true;
            }
        }

        if (comptime feat.symbol) {
            if (c.kind == .object) {
                if (c.lookupSymbol(SymbolRuntime.ASYNC_ITERATOR_ID)) |sl| return sl.isCall();
            }
        }

        return c.kind == .web_stream and c.data.web_stream.?.kind == .readable;
    }

    fn stopAsyncPump(st: *Collection, call_return: bool) void {
        if (st.items[2].asBool()) return;
        st.items[2] = boolean(true);
        const iter_v = st.items[0];
        st.items[0] = .undef;
        st.items[1].replace(.undef);
        defer iter_v.drop();
        if (call_return and !iter_v.isUndef()) {
            const rp = AsyncIterOps.callMethod(iter_v, 1, .undef);
            defer rp.drop();
            if (rp.isCol() and rp.asCol().kind == .promise) {
                PromiseBuiltin.attachReaction(
                    rp.asCol(),
                    .{ .on_rejected = Callable.make(WebStreams.resolveUndefFn, 1, 0, &.{}) },
                );
            }
        }
    }

    fn fromAsyncOnNext(frame: Frame) V {
        defer frame.releaseExtra(1);
        const res = Builtins.arg(frame.args, 0);
        defer res.drop();
        const st = frame.env[0].asCol();
        if (st.items[2].asBool()) return .undef;
        const r_col = st.items[1].asCol();
        const ns = r_col.data.node_stream.?;
        if (ns.destroyed) {
            stopAsyncPump(st, true);
            return .undef;
        }

        const is_obj = res.isCol() and res.asCol().kind == .object;
        const is_done = if (is_obj)
            (if (res.asCol().lookup("done")) |d|
                d.truthy()
            else
                false)
        else
            true;
        const val: V = if (!is_done)
            (if (res.asCol().lookup("value")) |sl|
                sl.*
            else
                .undef)
        else
            .nil;
        if (is_done or val.isNil()) {
            _ = NodeStream.pushInternal(r_col, .nil, .undef);
            stopAsyncPump(st, st.items[3].asBool());
            return .undef;
        }

        _ = NodeStream.pushInternal(r_col, val, .undef);
        if (pending != null) {
            const err = Flow.caught();
            defer err.drop();
            NodeStream.destroyInternal(r_col, err);
            stopAsyncPump(st, true);
            return .undef;
        }

        if (ns.push_eof or ns.destroyed) {
            stopAsyncPump(st, st.items[3].asBool());
        } else {
            fromAsyncStep(st);
        }

        return .undef;
    }

    fn fromAsyncOnErr(frame: Frame) V {
        defer frame.releaseExtra(1);
        const err = Builtins.arg(frame.args, 0);
        defer err.drop();
        const st = frame.env[0].asCol();
        if (st.items[2].asBool()) return .undef;
        NodeStream.destroyInternal(st.items[1].asCol(), err);
        stopAsyncPump(st, st.items[3].asBool());
        return .undef;
    }

    fn fromAsyncStep(st: *Collection) void {
        if (st.items[2].asBool()) return;
        const p = AsyncIterOps.callMethod(st.items[0], 0, .undef);
        defer p.drop();
        WebStreams.attach2(p.asCol(), fromAsyncOnNext, fromAsyncOnErr, &.{V.makeCol(st)});
    }

    fn fromAsyncWithRole(role: NodeStreamObj.Role, src: V, opt: V, default_om: bool) V {
        if (!use_arc) fail("node:stream requires ARC");
        const s = allocator.create(NodeStreamObj) catch @panic("out of memory");
        s.* = .{ .role = role };
        if (!NodeStream.applyOptions(s, opt, default_om)) {
            s.clearCallbacks();
            allocator.destroy(s);
            return .undef;
        }

        if (role == .duplex) {
            s.writable_ended = true;
            s.writable_finished = true;
            s.finish_emitted = true;
        }

        const is_web = isWebKind(src, .readable);
        const iter = AsyncIterOps.init(src.read());
        if (pending != null) {
            iter.drop();
            s.clearCallbacks();
            allocator.destroy(s);
            return .undef;
        }

        StreamRuntime.all_streams.append(allocator, s) catch @panic("out of memory");
        const r_v = Collection.makeNodeStream(s);
        const st = Collection.make(true, &.{ iter, r_v.read(), boolean(false), boolean(is_web) });
        defer st.drop();
        fromAsyncStep(st.asCol());
        return r_v;
    }

    fn readableFromAsyncOpts(src: V, opt: V, default_om: bool) V {
        return fromAsyncWithRole(.readable, src, opt, default_om);
    }

    fn readableFromAsync(src: V) V {
        return readableFromAsyncOpts(src, .undef, true);
    }

    fn rToWebOnData(frame: Frame) V {
        defer Builtins.release(frame.args);
        if (frame.env[0].asCol().items[0].asBool()) return .undef;
        const owner = frame.env[1].asCol().data.web_stream.?.owner orelse return .undef;
        const rs = owner.data.web_stream.?;
        if (rs.r_state == .readable and !rs.r_close_requested) {
            WebStreams.enqueueChunk(rs, Builtins.arg(frame.args, 0).read());
        }

        return .undef;
    }

    fn rToWebOnEnd(frame: Frame) V {
        defer Builtins.release(frame.args);
        const done_box = frame.env[0].asCol();
        if (done_box.items[0].asBool()) return .undef;
        done_box.items[0] = boolean(true);
        const owner = frame.env[1].asCol().data.web_stream.?.owner orelse return .undef;
        WebStreams.requestCloseReadable(owner.data.web_stream.?);
        return .undef;
    }

    fn rToWebOnErr(frame: Frame) V {
        defer Builtins.release(frame.args);
        const done_box = frame.env[0].asCol();
        if (done_box.items[0].asBool()) return .undef;
        done_box.items[0] = boolean(true);
        const owner = frame.env[1].asCol().data.web_stream.?.owner orelse return .undef;
        WebStreams.errorReadable(owner.data.web_stream.?, Builtins.arg(frame.args, 0));
        return .undef;
    }

    fn rToWebStart(frame: Frame) V {
        defer Builtins.release(frame.args);
        const ctrl = Builtins.arg(frame.args, 0);
        const ns_col = frame.env[0].asCol();
        const done_box = frame.env[1];
        const ns = ns_col.data.node_stream.?;
        const rs = ctrl.asCol().data.web_stream.?.owner.?.data.web_stream.?;
        if (!ns.errored.isUndef()) {
            done_box.asCol().items[0] = boolean(true);
            WebStreams.errorReadable(rs, ns.errored);
            return .undef;
        }

        if (ns.readable_ended or ns.destroyed) {
            done_box.asCol().items[0] = boolean(true);
            WebStreams.requestCloseReadable(rs);
            return .undef;
        }

        addListener(ns, "data", rToWebOnData, 1, false, &.{ done_box.read(), ctrl.read() });
        addListener(ns, "end", rToWebOnEnd, 0, true, &.{ done_box.read(), ctrl.read() });
        addListener(ns, "error", rToWebOnErr, 1, true, &.{ done_box.read(), ctrl.read() });
        addListener(ns, "close", rToWebOnEnd, 0, true, &.{ done_box.read(), ctrl.read() });
        ns.flowing = true;
        ns.paused = false;
        NodeStream.scheduleDrain(ns_col);
        return .undef;
    }

    fn rToWebCancel(frame: Frame) V {
        defer Builtins.release(frame.args);
        frame.env[1].asCol().items[0] = boolean(true);
        NodeStream.destroyInternal(frame.env[0].asCol(), Builtins.arg(frame.args, 0));
        return .undef;
    }

    fn readableToWeb(args: []const V) V {
        if (!use_arc) fail("node:stream requires ARC");
        defer Builtins.release(args);
        const src = Builtins.arg(args, 0);
        if (!src.isCol() or src.asCol().kind != .node_stream or
            !src.asCol().data.node_stream.?.isReadable())
        {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"streamReadable\" argument must be an instance of Readable",
            );
        }

        const done_box = Collection.make(true, &.{boolean(false)});
        defer done_box.drop();
        const opts = Collection.make(false, &.{
            str("start"),  Callable.make(rToWebStart, 1, 0, &.{ src.read(), done_box.read() }),
            str("cancel"), Callable.make(rToWebCancel, 1, 0, &.{ src.read(), done_box.read() }),
        });
        return WebStreams.readableNew(&.{opts});
    }

    fn wToWebErrListener(frame: Frame) V {
        defer Builtins.release(frame.args);
        const owner = frame.env[0].asCol().data.web_stream.?.owner orelse return .undef;
        WebStreamOps.errorWritable(owner.data.web_stream.?, Builtins.arg(frame.args, 0));
        return .undef;
    }

    fn wToWebStart(frame: Frame) V {
        defer Builtins.release(frame.args);
        const ctrl = Builtins.arg(frame.args, 0);
        const ns = frame.env[0].asCol().data.node_stream.?;
        if (!ns.errored.isUndef()) {
            if (ctrl.asCol().data.web_stream.?.owner) |o| {
                WebStreamOps.errorWritable(o.data.web_stream.?, ns.errored);
            }

            return .undef;
        }

        addListener(ns, "error", wToWebErrListener, 1, true, &.{ctrl.read()});
        return .undef;
    }

    fn wToWebSettle(frame: Frame) V {
        defer Builtins.release(frame.args);
        if (frame.env.len > 1) {
            const settled = frame.env[1].asCol();
            if (settled.items[0].asBool()) return .undef;
            settled.items[0] = boolean(true);
        }

        const err = Builtins.arg(frame.args, 0);
        if (!err.isUndef() and !err.isNil()) {
            PromiseBuiltin.rejectPromise(frame.env[0].asCol(), err.read());
        } else PromiseBuiltin.resolvePromise(frame.env[0].asCol(), .undef);
        return .undef;
    }

    fn wToWebWrite(frame: Frame) V {
        defer Builtins.release(frame.args);
        const p = Collection.makePromise();
        const cb = Callable.make(wToWebSettle, 1, 0, &.{p.read()});
        defer cb.drop();
        _ = NodeStreamOps.writeChunk(frame.env[0].asCol(), Builtins.arg(frame.args, 0), .undef, cb);
        if (pending != null) PromiseBuiltin.rejectPromise(p.asCol(), Flow.caught());
        return p;
    }

    fn wToWebClose(frame: Frame) V {
        defer Builtins.release(frame.args);
        const ns_col = frame.env[0].asCol();
        const ns = ns_col.data.node_stream.?;
        const p = Collection.makePromise();
        const settled = Collection.make(true, &.{boolean(false)});
        defer settled.drop();
        const on_fin = Callable.make(wToWebSettle, 1, 0, &.{ p.read(), settled.read() });
        defer on_fin.drop();
        addListener(ns, "error", wToWebSettle, 1, true, &.{ p.read(), settled.read() });
        addListener(ns, "close", wToWebSettle, 0, true, &.{ p.read(), settled.read() });
        NodeStreamOps.endOp(ns_col, &.{on_fin}).drop();
        if (pending != null and !settled.asCol().items[0].asBool()) {
            settled.asCol().items[0] = boolean(true);
            PromiseBuiltin.rejectPromise(p.asCol(), Flow.caught());
        }

        return p;
    }

    fn wToWebAbort(frame: Frame) V {
        defer Builtins.release(frame.args);
        NodeStream.destroyInternal(frame.env[0].asCol(), Builtins.arg(frame.args, 0));
        return .undef;
    }

    fn writableToWeb(args: []const V) V {
        if (!use_arc) fail("node:stream requires ARC");
        defer Builtins.release(args);
        const dst = Builtins.arg(args, 0);
        if (!dst.isCol() or dst.asCol().kind != .node_stream or
            !dst.asCol().data.node_stream.?.isWritable())
        {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"streamWritable\" argument must be an instance of Writable",
            );
        }

        const sink = Collection.make(false, &.{
            str("start"), Callable.make(wToWebStart, 1, 0, &.{dst.read()}),
            str("write"), Callable.make(wToWebWrite, 2, 0, &.{dst.read()}),
            str("close"), Callable.make(wToWebClose, 0, 0, &.{dst.read()}),
            str("abort"), Callable.make(wToWebAbort, 1, 0, &.{dst.read()}),
        });
        return WebStreams.writableNew(&.{sink});
    }

    const Pred = enum { errored, destroyed, readable, writable, disturbed };

    fn streamPred(comptime p: Pred, args: []const V) V {
        defer Builtins.release(args);
        const v = Builtins.arg(args, 0);
        const non_res: V = if (comptime p == .readable or p == .writable or p == .destroyed)
            .nil
        else
            boolean(false);
        if (!v.isCol()) return non_res;
        if (v.asCol().kind == .node_stream) {
            const ns = v.asCol().data.node_stream.?;
            return switch (p) {
                .errored => boolean(!ns.errored.isUndef()),
                .destroyed => boolean(ns.destroyed),
                .readable => if (!ns.isReadable())
                    .nil
                else
                    boolean(!ns.destroyed and !ns.end_emitted and ns.errored.isUndef()),
                .writable => if (!ns.isWritable())
                    .nil
                else
                    boolean(!ns.destroyed and !ns.writable_ended and !ns.writable_finished and
                        ns.errored.isUndef()),
                .disturbed => boolean(ns.flowing or ns.end_emitted or ns.destroyed or ns.closed),
            };
        }

        if (v.asCol().kind == .web_stream) {
            const ws = v.asCol().data.web_stream.?;
            return switch (p) {
                .errored => boolean(switch (ws.kind) {
                    .readable => ws.r_state == .errored,
                    .writable => ws.w_state == .errored,
                    .transform, .compression, .decompression => (ws.t_readable != null and
                        ws.t_readable.?.data.web_stream.?.r_state == .errored) or
                        (ws.t_writable != null and ws.t_writable.?.data.web_stream.?.w_state == .errored),
                    else => false,
                }),
                .destroyed => boolean(if (ws.kind == .readable)
                    ws.r_state != .readable
                else if (ws.kind == .writable)
                    ws.w_state != .readable
                else
                    false),
                .readable => if (ws.kind == .readable)
                    boolean(ws.r_state == .readable)
                else
                    .nil,
                .writable => if (ws.kind == .writable)
                    boolean(ws.w_state == .readable and !ws.w_closing)
                else
                    .nil,
                .disturbed => boolean(if (ws.kind == .readable)
                    ws.r_locked or ws.r_state != .readable
                else if (ws.kind == .writable)
                    ws.w_locked or ws.w_state != .readable
                else
                    false),
            };
        }

        return non_res;
    }

    fn isErrored(args: []const V) V {
        return streamPred(.errored, args);
    }

    fn isDestroyed(args: []const V) V {
        return streamPred(.destroyed, args);
    }

    fn isReadable(args: []const V) V {
        return streamPred(.readable, args);
    }

    fn isWritable(args: []const V) V {
        return streamPred(.writable, args);
    }

    fn isDisturbed(args: []const V) V {
        return streamPred(.disturbed, args);
    }

    fn duplexToWeb(args: []const V) V {
        if (!use_arc) fail("node:stream requires ARC");
        defer Builtins.release(args);
        const src = Builtins.arg(args, 0);
        if (!src.isCol() or src.asCol().kind != .node_stream or
            !src.asCol().data.node_stream.?.matchesRole(.duplex))
        {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"streamDuplex\" argument must be an instance of Duplex",
            );
        }

        const r = readableToWeb(&.{src.read()});
        if (pending != null) {
            r.drop();
            return .undef;
        }

        const w = writableToWeb(&.{src.read()});
        if (pending != null) {
            r.drop();
            w.drop();
            return .undef;
        }

        return Collection.make(false, &.{ str("readable"), r, str("writable"), w });
    }
};
