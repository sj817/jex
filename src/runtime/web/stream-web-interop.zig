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
const Iterator = _zls.Iterator;
const NodeStream = _zls.NodeStream;
const NodeStreamExtra = _zls.NodeStreamExtra;
const NodeStreamObj = _zls.NodeStreamObj;
const NodeStreamOps = _zls.NodeStreamOps;
const PromiseBuiltin = _zls.PromiseBuiltin;
const RtHelpers = _zls.RtHelpers;
const StreamPipeline = _zls.StreamPipeline;
const StreamRuntime = _zls.StreamRuntime;
const SymbolRuntime = _zls.SymbolRuntime;
const V = _zls.V;
const WebStreamObj = _zls.WebStreamObj;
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
    fn isAsyncIterable(v: V) bool {
        if (v != .collection) return false;
        const c = v.collection;
        if (comptime feat.async_rt) if (c.kind == .async_frame and c.data.async_frame.?.gen_mode == .async_gen) return true;
        if (comptime feat.symbol) if (c.kind == .object) if (c.lookupSymbol(SymbolRuntime.ASYNC_ITERATOR_ID)) |sl| return sl.* == .callable;
        return c.kind == .web_stream and c.data.web_stream.?.kind == .readable;
    }
    fn stopAsyncPump(st: *Collection, call_return: bool) void {
        if (st.items[2].boolean) return;
        st.items[2] = boolean(true);
        const iter_v = st.items[0];
        st.items[0] = .undef;
        st.items[1].replace(.undef);
        defer iter_v.drop();
        if (call_return and iter_v != .undef) {
            const rp = AsyncIterOps.callMethod(iter_v, 1, .undef);
            defer rp.drop();
            if (rp == .collection and rp.collection.kind == .promise) {
                PromiseBuiltin.attachReaction(rp.collection, .{ .on_rejected = Callable.make(WebStreams.resolveUndefFn, 1, 0, &.{}) });
            }
        }
    }
    fn fromAsyncOnNext(frame: Frame) V {
        defer frame.releaseExtra(1);
        const res = Builtins.arg(frame.args, 0);
        defer res.drop();
        const st = frame.env[0].collection;
        if (st.items[2].boolean) return .undef;
        const r_col = st.items[1].collection;
        const ns = r_col.data.node_stream.?;
        if (ns.destroyed) {
            stopAsyncPump(st, true);
            return .undef;
        }
        const is_obj = res == .collection and res.collection.kind == .object;
        const is_done = if (is_obj) (if (res.collection.lookup("done")) |d| d.truthy() else false) else true;
        const val: V = if (!is_done) (if (res.collection.lookup("value")) |sl| sl.* else .undef) else .nil;
        if (is_done or val == .nil) {
            _ = NodeStream.pushInternal(r_col, .nil, .undef);
            stopAsyncPump(st, st.items[3].boolean);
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
        if (ns.push_eof or ns.destroyed) stopAsyncPump(st, st.items[3].boolean) else fromAsyncStep(st);
        return .undef;
    }
    fn fromAsyncOnErr(frame: Frame) V {
        defer frame.releaseExtra(1);
        const err = Builtins.arg(frame.args, 0);
        defer err.drop();
        const st = frame.env[0].collection;
        if (st.items[2].boolean) return .undef;
        NodeStream.destroyInternal(st.items[1].collection, err);
        stopAsyncPump(st, st.items[3].boolean);
        return .undef;
    }
    fn fromAsyncStep(st: *Collection) void {
        if (st.items[2].boolean) return;
        const p = AsyncIterOps.callMethod(st.items[0], 0, .undef);
        defer p.drop();
        WebStreams.attach2(p.collection, fromAsyncOnNext, fromAsyncOnErr, &.{.{ .collection = st }});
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
        fromAsyncStep(st.collection);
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
        if (frame.env[0].collection.items[0].boolean) return .undef;
        const owner = frame.env[1].collection.data.web_stream.?.owner orelse return .undef;
        const rs = owner.data.web_stream.?;
        if (rs.r_state == .readable and !rs.r_close_requested) WebStreams.enqueueChunk(rs, Builtins.arg(frame.args, 0).read());
        return .undef;
    }
    fn rToWebOnEnd(frame: Frame) V {
        defer Builtins.release(frame.args);
        const done_box = frame.env[0].collection;
        if (done_box.items[0].boolean) return .undef;
        done_box.items[0] = boolean(true);
        const owner = frame.env[1].collection.data.web_stream.?.owner orelse return .undef;
        WebStreams.requestCloseReadable(owner.data.web_stream.?);
        return .undef;
    }
    fn rToWebOnErr(frame: Frame) V {
        defer Builtins.release(frame.args);
        const done_box = frame.env[0].collection;
        if (done_box.items[0].boolean) return .undef;
        done_box.items[0] = boolean(true);
        const owner = frame.env[1].collection.data.web_stream.?.owner orelse return .undef;
        WebStreams.errorReadable(owner.data.web_stream.?, Builtins.arg(frame.args, 0));
        return .undef;
    }
    fn rToWebStart(frame: Frame) V {
        defer Builtins.release(frame.args);
        const ctrl = Builtins.arg(frame.args, 0);
        const ns_col = frame.env[0].collection;
        const done_box = frame.env[1];
        const ns = ns_col.data.node_stream.?;
        const rs = ctrl.collection.data.web_stream.?.owner.?.data.web_stream.?;
        if (ns.errored != .undef) {
            done_box.collection.items[0] = boolean(true);
            WebStreams.errorReadable(rs, ns.errored);
            return .undef;
        }
        if (ns.readable_ended or ns.destroyed) {
            done_box.collection.items[0] = boolean(true);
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
        frame.env[1].collection.items[0] = boolean(true);
        NodeStream.destroyInternal(frame.env[0].collection, Builtins.arg(frame.args, 0));
        return .undef;
    }
    fn readableToWeb(args: []const V) V {
        if (!use_arc) fail("node:stream requires ARC");
        defer Builtins.release(args);
        const src = Builtins.arg(args, 0);
        if (src != .collection or src.collection.kind != .node_stream or !src.collection.data.node_stream.?.isReadable()) {
            return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"streamReadable\" argument must be an instance of Readable");
        }
        const done_box = Collection.make(true, &.{boolean(false)});
        defer done_box.drop();
        const opts = Collection.make(false, &.{
            str("start"),  Callable.make(rToWebStart, 1, 0, &.{ src.read(), done_box.read() }),
            str("cancel"), Callable.make(rToWebCancel, 1, 0, &.{ src.read(), done_box.read() }),
        });
        return WebStreams.readableNew(&.{opts});
    }
    fn readableFromWeb(args: []const V) V {
        if (!use_arc) fail("node:stream requires ARC");
        defer Builtins.release(args);
        const src = Builtins.arg(args, 0);
        if (src != .collection or src.collection.kind != .web_stream or src.collection.data.web_stream.?.kind != .readable) {
            return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"readableStream\" argument must be an instance of ReadableStream");
        }
        return readableFromAsyncOpts(src, Builtins.arg(args, 1), false);
    }
    fn wToWebErrListener(frame: Frame) V {
        defer Builtins.release(frame.args);
        const owner = frame.env[0].collection.data.web_stream.?.owner orelse return .undef;
        WebStreamOps.errorWritable(owner.data.web_stream.?, Builtins.arg(frame.args, 0));
        return .undef;
    }
    fn wToWebStart(frame: Frame) V {
        defer Builtins.release(frame.args);
        const ctrl = Builtins.arg(frame.args, 0);
        const ns = frame.env[0].collection.data.node_stream.?;
        if (ns.errored != .undef) {
            if (ctrl.collection.data.web_stream.?.owner) |o| WebStreamOps.errorWritable(o.data.web_stream.?, ns.errored);
            return .undef;
        }
        addListener(ns, "error", wToWebErrListener, 1, true, &.{ctrl.read()});
        return .undef;
    }
    fn wToWebSettle(frame: Frame) V {
        defer Builtins.release(frame.args);
        if (frame.env.len > 1) {
            const settled = frame.env[1].collection;
            if (settled.items[0].boolean) return .undef;
            settled.items[0] = boolean(true);
        }
        const err = Builtins.arg(frame.args, 0);
        if (err != .undef and err != .nil) {
            PromiseBuiltin.rejectPromise(frame.env[0].collection, err.read());
        } else PromiseBuiltin.resolvePromise(frame.env[0].collection, .undef);
        return .undef;
    }
    fn wToWebWrite(frame: Frame) V {
        defer Builtins.release(frame.args);
        const p = Collection.makePromise();
        const cb = Callable.make(wToWebSettle, 1, 0, &.{p.read()});
        defer cb.drop();
        _ = NodeStreamOps.writeChunk(frame.env[0].collection, Builtins.arg(frame.args, 0), .undef, cb);
        if (pending != null) PromiseBuiltin.rejectPromise(p.collection, Flow.caught());
        return p;
    }
    fn wToWebClose(frame: Frame) V {
        defer Builtins.release(frame.args);
        const ns_col = frame.env[0].collection;
        const ns = ns_col.data.node_stream.?;
        const p = Collection.makePromise();
        const settled = Collection.make(true, &.{boolean(false)});
        defer settled.drop();
        const on_fin = Callable.make(wToWebSettle, 1, 0, &.{ p.read(), settled.read() });
        defer on_fin.drop();
        addListener(ns, "error", wToWebSettle, 1, true, &.{ p.read(), settled.read() });
        addListener(ns, "close", wToWebSettle, 0, true, &.{ p.read(), settled.read() });
        NodeStreamOps.endOp(ns_col, &.{on_fin}).drop();
        if (pending != null and !settled.collection.items[0].boolean) {
            settled.collection.items[0] = boolean(true);
            PromiseBuiltin.rejectPromise(p.collection, Flow.caught());
        }
        return p;
    }
    fn wToWebAbort(frame: Frame) V {
        defer Builtins.release(frame.args);
        NodeStream.destroyInternal(frame.env[0].collection, Builtins.arg(frame.args, 0));
        return .undef;
    }
    fn writableToWeb(args: []const V) V {
        if (!use_arc) fail("node:stream requires ARC");
        defer Builtins.release(args);
        const dst = Builtins.arg(args, 0);
        if (dst != .collection or dst.collection.kind != .node_stream or !dst.collection.data.node_stream.?.isWritable()) {
            return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"streamWritable\" argument must be an instance of Writable");
        }
        const sink = Collection.make(false, &.{
            str("start"), Callable.make(wToWebStart, 1, 0, &.{dst.read()}),
            str("write"), Callable.make(wToWebWrite, 2, 0, &.{dst.read()}),
            str("close"), Callable.make(wToWebClose, 0, 0, &.{dst.read()}),
            str("abort"), Callable.make(wToWebAbort, 1, 0, &.{dst.read()}),
        });
        return WebStreams.writableNew(&.{sink});
    }
    fn wFromWebOk(frame: Frame) V {
        defer Builtins.release(frame.args);
        if (frame.env.len > 1) _ = WebStreamOps.releaseLock(frame.env[1].collection.data.web_stream.?);
        frame.env[0].callable.call(&.{}).drop();
        return .undef;
    }
    fn wFromWebErr(frame: Frame) V {
        defer frame.releaseExtra(1);
        const err = Builtins.arg(frame.args, 0);
        if (frame.env.len > 1) _ = WebStreamOps.releaseLock(frame.env[1].collection.data.web_stream.?);
        frame.env[0].callable.call(&.{err}).drop();
        return .undef;
    }
    fn wFromWebWrite(frame: Frame) V {
        defer Builtins.release(frame.args);
        const p = WebStreamOps.writerWrite(frame.env[0].collection, Builtins.arg(frame.args, 0));
        defer p.drop();
        WebStreams.attach2(p.collection, wFromWebOk, wFromWebErr, &.{Builtins.arg(frame.args, 2)});
        return .undef;
    }
    fn wFromWebFinal(frame: Frame) V {
        defer Builtins.release(frame.args);
        const writer_v = frame.env[0];
        const p = WebStreamOps.closeDispatch(writer_v.collection);
        defer p.drop();
        WebStreams.attach2(p.collection, wFromWebOk, wFromWebErr, &.{ Builtins.arg(frame.args, 0), writer_v });
        return .undef;
    }
    fn wFromWebClose(frame: Frame) V {
        defer Builtins.release(frame.args);
        const w = frame.env[0].collection.data.web_stream.?;
        if (w.owner != null) _ = WebStreamOps.releaseLock(w);
        return .undef;
    }
    fn addListener(ns: *NodeStreamObj, ev: []const u8, code: *const fn (Frame) V, arity: usize, once: bool, env: []const V) void {
        const f = Callable.make(code, arity, 0, env);
        defer f.drop();
        ns.addListener(ev, f, once);
    }
    fn isWebKind(v: V, kind: WebStreamObj.Kind) bool {
        return v == .collection and v.collection.kind == .web_stream and v.collection.data.web_stream.?.kind == kind;
    }
    fn isNodeRole(v: V, want_read: bool) bool {
        return v == .collection and v.collection.kind == .node_stream and (if (want_read) v.collection.data.node_stream.?.isReadable() else v.collection.data.node_stream.?.isWritable());
    }
    fn openWebWritable(role: NodeStreamObj.Role, w_v: V, r_v: ?V, opt: V) V {
        const writer_v = WebStreamOps.acquireLock(w_v.collection, true);
        if (pending != null) {
            writer_v.drop();
            return .undef;
        }
        defer writer_v.drop();
        const s = allocator.create(NodeStreamObj) catch @panic("out of memory");
        s.* = .{ .role = role };
        const ok = NodeStream.applyOptions(s, opt, false);
        const iter_opt: ?V = if (ok) (if (r_v) |rv| AsyncIterOps.init(rv.read()) else null) else null;
        if (!ok or pending != null) {
            if (iter_opt) |it| it.drop();
            _ = WebStreamOps.releaseLock(writer_v.collection.data.web_stream.?);
            s.clearCallbacks();
            allocator.destroy(s);
            return .undef;
        }
        if (r_v == null and role == .duplex) {
            s.readable_ended = true;
            s.end_emitted = true;
            s.push_eof = true;
        }
        s.write_hook = Callable.make(wFromWebWrite, 3, 0, &.{writer_v.read()});
        s.final_hook = Callable.make(wFromWebFinal, 1, 0, &.{writer_v.read()});
        addListener(s, "close", wFromWebClose, 0, true, &.{writer_v.read()});
        StreamRuntime.all_streams.append(allocator, s) catch @panic("out of memory");
        const out_v = Collection.makeNodeStream(s);
        if (iter_opt) |iter| {
            const st = Collection.make(true, &.{ iter, out_v.read(), boolean(false), boolean(true) });
            defer st.drop();
            fromAsyncStep(st.collection);
        }
        return out_v;
    }
    fn writableFromWeb(args: []const V) V {
        if (!use_arc) fail("node:stream requires ARC");
        defer Builtins.release(args);
        const dst = Builtins.arg(args, 0);
        if (!isWebKind(dst, .writable)) {
            return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"writableStream\" argument must be an instance of WritableStream");
        }
        return openWebWritable(.writable, dst, null, Builtins.arg(args, 1));
    }
    const Pred = enum { errored, destroyed, readable, writable, disturbed };
    fn streamPred(comptime p: Pred, args: []const V) V {
        defer Builtins.release(args);
        const v = Builtins.arg(args, 0);
        const non_res: V = if (comptime p == .readable or p == .writable or p == .destroyed) .nil else boolean(false);
        if (v != .collection) return non_res;
        if (v.collection.kind == .node_stream) {
            const ns = v.collection.data.node_stream.?;
            return switch (p) {
                .errored => boolean(ns.errored != .undef),
                .destroyed => boolean(ns.destroyed),
                .readable => if (!ns.isReadable()) .nil else boolean(!ns.destroyed and !ns.end_emitted and ns.errored == .undef),
                .writable => if (!ns.isWritable()) .nil else boolean(!ns.destroyed and !ns.writable_ended and !ns.writable_finished and ns.errored == .undef),
                .disturbed => boolean(ns.flowing or ns.end_emitted or ns.destroyed or ns.closed),
            };
        }
        if (v.collection.kind == .web_stream) {
            const ws = v.collection.data.web_stream.?;
            return switch (p) {
                .errored => boolean(switch (ws.kind) {
                    .readable => ws.r_state == .errored,
                    .writable => ws.w_state == .errored,
                    .transform, .compression, .decompression => (ws.t_readable != null and ws.t_readable.?.data.web_stream.?.r_state == .errored) or (ws.t_writable != null and ws.t_writable.?.data.web_stream.?.w_state == .errored),
                    else => false,
                }),
                .destroyed => boolean(if (ws.kind == .readable) ws.r_state != .readable else if (ws.kind == .writable) ws.w_state != .readable else false),
                .readable => if (ws.kind == .readable) boolean(ws.r_state == .readable) else .nil,
                .writable => if (ws.kind == .writable) boolean(ws.w_state == .readable and !ws.w_closing) else .nil,
                .disturbed => boolean(if (ws.kind == .readable) ws.r_locked or ws.r_state != .readable else if (ws.kind == .writable) ws.w_locked or ws.w_state != .readable else false),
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
        if (src != .collection or src.collection.kind != .node_stream or !src.collection.data.node_stream.?.matchesRole(.duplex)) {
            return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"streamDuplex\" argument must be an instance of Duplex");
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
    fn duplexFromWeb(args: []const V) V {
        if (!use_arc) fail("node:stream requires ARC");
        defer Builtins.release(args);
        const pair = Builtins.arg(args, 0);
        const is_xform = isWebKind(pair, .transform) or isWebKind(pair, .compression) or isWebKind(pair, .decompression);
        if (pair != .collection or (pair.collection.kind != .object and !is_xform)) {
            return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"pair\" argument must be an object with readable and writable properties");
        }
        const r_v = Collection.getBorrowed(pair, str("readable"));
        defer r_v.drop();
        if (pending != null) return .undef;
        const w_v = Collection.getBorrowed(pair, str("writable"));
        defer w_v.drop();
        if (pending != null) return .undef;
        if (!isWebKind(r_v, .readable)) return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"pair.readable\" property must be an instance of ReadableStream");
        if (!isWebKind(w_v, .writable)) return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"pair.writable\" property must be an instance of WritableStream");
        return openWebWritable(.duplex, w_v, r_v, Builtins.arg(args, 1));
    }
    fn bridgeNodePair(r_v: V, w_v: V) V {
        const outer = NodeStream.create(.duplex, &.{});
        const os = outer.collection.data.node_stream.?;
        if (r_v != .undef) {
            os.readable_object_mode = r_v.collection.data.node_stream.?.readable_object_mode;
            os.encoding = r_v.collection.data.node_stream.?.encoding;
        } else {
            os.readable_ended = true;
            os.end_emitted = true;
            os.push_eof = true;
        }
        if (w_v != .undef) os.writable_object_mode = w_v.collection.data.node_stream.?.writable_object_mode else {
            os.writable_ended = true;
            os.writable_finished = true;
            os.finish_emitted = true;
        }
        os.object_mode = os.readable_object_mode and os.writable_object_mode;
        for ([_]V{ r_v, w_v }) |sv| if (sv != .undef) {
            const ns = sv.collection.data.node_stream.?;
            if (ns.errored != .undef or ns.destroyed) {
                const err = StreamPipeline.prematureOrErr(ns);
                defer err.drop();
                if (r_v != .undef) NodeStream.destroyInternal(r_v.collection, .undef);
                if (w_v != .undef) NodeStream.destroyInternal(w_v.collection, .undef);
                NodeStream.destroyInternal(outer.collection, err);
                return outer;
            }
        };
        const same = r_v != .undef and w_v != .undef and r_v.collection.id == w_v.collection.id;
        const inner = if (r_v != .undef and w_v != .undef and !same) Collection.make(true, &.{ r_v.read(), w_v.read() }) else if (r_v != .undef) Collection.make(true, &.{r_v.read()}) else Collection.make(true, &.{w_v.read()});
        const st = Collection.make(true, &.{ boolean(false), w_v.read(), w_v.read(), outer.read(), inner });
        defer st.drop();
        addListener(os, "close", NodeStreamExtra.composeOuterCloseFn, 0, true, &.{st.read()});
        if (w_v != .undef) {
            os.write_hook = Callable.make(NodeStreamExtra.composeWriteHook, 3, 0, &.{st.read()});
            os.final_hook = Callable.make(NodeStreamExtra.composeFinalHook, 1, 0, &.{st.read()});
            if (!same) addListener(w_v.collection.data.node_stream.?, "error", NodeStreamExtra.composeErrFn, 1, true, &.{st.read()});
        }
        if (r_v != .undef) {
            const rs = r_v.collection.data.node_stream.?;
            addListener(rs, "data", NodeStreamExtra.composeDataFn, 1, false, &.{st.read()});
            addListener(rs, "end", NodeStreamExtra.composeEndFn, 0, true, &.{st.read()});
            addListener(rs, "error", NodeStreamExtra.composeErrFn, 1, true, &.{st.read()});
            rs.flowing = true;
            rs.paused = false;
            NodeStream.scheduleDrain(r_v.collection);
            if (rs.readable_ended) _ = NodeStream.pushInternal(outer.collection, .nil, .undef);
        }
        return outer;
    }
    fn duplexFromPairObj(src: V) ?V {
        const r_v = Collection.getBorrowed(src, str("readable"));
        defer r_v.drop();
        if (pending != null) return .undef;
        const w_v = Collection.getBorrowed(src, str("writable"));
        defer w_v.drop();
        if (pending != null) return .undef;
        const has_r = r_v != .undef and r_v != .nil;
        const has_w = w_v != .undef and w_v != .nil;
        if (!has_r and !has_w) return null;
        if (has_r and !isWebKind(r_v, .readable) and !isNodeRole(r_v, true)) return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"readable\" property must be a readable stream");
        if (has_w and !isWebKind(w_v, .writable) and !isNodeRole(w_v, false)) return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"writable\" property must be a writable stream");
        if (has_r and has_w) {
            if (isWebKind(r_v, .readable) and isWebKind(w_v, .writable)) return openWebWritable(.duplex, w_v, r_v, .undef);
            if (isNodeRole(r_v, true) and isNodeRole(w_v, false)) return bridgeNodePair(r_v, w_v);
            return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"body\" pair must contain valid readable and writable streams");
        }
        if (has_r) return if (isWebKind(r_v, .readable)) fromAsyncWithRole(.duplex, r_v, .undef, false) else bridgeNodePair(r_v, .undef);
        return if (isWebKind(w_v, .writable)) openWebWritable(.duplex, w_v, null, .undef) else bridgeNodePair(.undef, w_v);
    }
    fn makeReadOnlyDuplex() *NodeStreamObj {
        const s = allocator.create(NodeStreamObj) catch @panic("out of memory");
        s.* = .{ .role = .duplex, .object_mode = true, .readable_object_mode = true, .writable_object_mode = true, .push_eof = true, .writable_ended = true, .writable_finished = true, .finish_emitted = true };
        return s;
    }
    fn duplexFrom(args: []const V) V {
        if (!use_arc) fail("node:stream requires ARC");
        defer Builtins.release(args);
        const src = Builtins.arg(args, 0);
        if (src == .collection and src.collection.kind == .node_stream) {
            const ns = src.collection.data.node_stream.?;
            if (ns.matchesRole(.duplex)) return src.read();
            return if (ns.isReadable()) bridgeNodePair(src, .undef) else bridgeNodePair(.undef, src);
        }
        if (src == .collection and src.collection.kind == .web_stream) {
            const ws = src.collection.data.web_stream.?;
            if (ws.kind == .readable) return fromAsyncWithRole(.duplex, src, .undef, false);
            if (ws.kind == .writable) return openWebWritable(.duplex, src, null, .undef);
            if (ws.kind == .transform or ws.kind == .compression or ws.kind == .decompression) return openWebWritable(.duplex, .{ .collection = ws.t_writable.? }, .{ .collection = ws.t_readable.? }, .undef);
        }
        if (src == .collection and src.collection.kind == .object) if (duplexFromPairObj(src)) |res| return res;
        if (src == .str or (src == .collection and (src.collection.kind == .bytes or src.collection.kind == .typed_array))) {
            const s = makeReadOnlyDuplex();
            if (src != .str or src.str.bytes.len > 0) s.read_queue.append(allocator, src.read()) catch @panic("out of memory");
            StreamRuntime.all_streams.append(allocator, s) catch @panic("out of memory");
            return Collection.makeNodeStream(s);
        }
        if (isAsyncIterable(src)) return fromAsyncWithRole(.duplex, src, .undef, true);
        if (Iterator.canIterate(src)) {
            const s = makeReadOnlyDuplex();
            var iter = Iterator.initBorrowed(src);
            defer iter.deinit();
            while (iter.next()) |item| {
                if (item == .nil) {
                    item.drop();
                    break;
                }
                s.read_queue.append(allocator, item) catch @panic("out of memory");
            }
            if (pending != null) {
                s.clearCallbacks();
                allocator.destroy(s);
                return .undef;
            }
            StreamRuntime.all_streams.append(allocator, s) catch @panic("out of memory");
            return Collection.makeNodeStream(s);
        }
        return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"body\" argument must be a string, Buffer, Uint8Array, Iterable, AsyncIterable, or Stream");
    }
};
