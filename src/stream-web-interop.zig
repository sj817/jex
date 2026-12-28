// Interop between Node.js streams, async iterables, and WHATWG Web Streams.
const StreamWebInterop = struct {
    fn isAsyncIterable(v: V) bool {
        if (v != .collection) return false;
        const c = v.collection;
        if (comptime feat.async_rt) if (c.kind == .async_frame and c.async_frame.?.gen_mode == .async_gen) return true;
        if (comptime feat.symbol) if (c.kind == .object) if (c.lookupSymbol(SymbolRuntime.ASYNC_ITERATOR_ID)) |sl| return sl.* == .callable;
        return c.kind == .web_stream and c.web_stream.?.kind == .readable;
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
        const ns = r_col.node_stream.?;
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
    fn readableFromAsyncOpts(src: V, opt: V, default_om: bool) V {
        if (!use_arc) fail("node:stream requires ARC");
        const s = allocator.create(NodeStreamObj) catch @panic("out of memory");
        s.* = .{ .role = .readable };
        if (!NodeStream.applyOptions(s, opt, default_om)) {
            s.clearCallbacks();
            allocator.destroy(s);
            return .undef;
        }
        const is_web = src == .collection and src.collection.kind == .web_stream and src.collection.web_stream.?.kind == .readable;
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
    fn readableFromAsync(src: V) V {
        return readableFromAsyncOpts(src, .undef, true);
    }
    fn rToWebOnData(frame: Frame) V {
        defer Builtins.release(frame.args);
        if (frame.env[0].collection.items[0].boolean) return .undef;
        const owner = frame.env[1].collection.web_stream.?.owner orelse return .undef;
        const rs = owner.web_stream.?;
        if (rs.r_state == .readable and !rs.r_close_requested) WebStreams.enqueueChunk(rs, Builtins.arg(frame.args, 0).read());
        return .undef;
    }
    fn rToWebOnEnd(frame: Frame) V {
        defer Builtins.release(frame.args);
        const done_box = frame.env[0].collection;
        if (done_box.items[0].boolean) return .undef;
        done_box.items[0] = boolean(true);
        const owner = frame.env[1].collection.web_stream.?.owner orelse return .undef;
        WebStreams.requestCloseReadable(owner.web_stream.?);
        return .undef;
    }
    fn rToWebOnErr(frame: Frame) V {
        defer Builtins.release(frame.args);
        const done_box = frame.env[0].collection;
        if (done_box.items[0].boolean) return .undef;
        done_box.items[0] = boolean(true);
        const owner = frame.env[1].collection.web_stream.?.owner orelse return .undef;
        WebStreams.errorReadable(owner.web_stream.?, Builtins.arg(frame.args, 0));
        return .undef;
    }
    fn rToWebStart(frame: Frame) V {
        defer Builtins.release(frame.args);
        const ctrl = Builtins.arg(frame.args, 0);
        const ns_col = frame.env[0].collection;
        const done_box = frame.env[1];
        const ns = ns_col.node_stream.?;
        const rs = ctrl.collection.web_stream.?.owner.?.web_stream.?;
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
        const on_data = Callable.make(rToWebOnData, 1, 0, &.{ done_box.read(), ctrl.read() });
        const on_end = Callable.make(rToWebOnEnd, 0, 0, &.{ done_box.read(), ctrl.read() });
        const on_err = Callable.make(rToWebOnErr, 1, 0, &.{ done_box.read(), ctrl.read() });
        const on_close = Callable.make(rToWebOnEnd, 0, 0, &.{ done_box.read(), ctrl.read() });
        defer {
            on_data.drop();
            on_end.drop();
            on_err.drop();
            on_close.drop();
        }
        ns.addListener("data", on_data, false);
        ns.addListener("end", on_end, true);
        ns.addListener("error", on_err, true);
        ns.addListener("close", on_close, true);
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
        if (src != .collection or src.collection.kind != .node_stream or !src.collection.node_stream.?.isReadable()) {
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
        if (src != .collection or src.collection.kind != .web_stream or src.collection.web_stream.?.kind != .readable) {
            return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"readableStream\" argument must be an instance of ReadableStream");
        }
        return readableFromAsyncOpts(src, Builtins.arg(args, 1), false);
    }
    fn wToWebErrListener(frame: Frame) V {
        defer Builtins.release(frame.args);
        const owner = frame.env[0].collection.web_stream.?.owner orelse return .undef;
        WebStreamOps.errorWritable(owner.web_stream.?, Builtins.arg(frame.args, 0));
        return .undef;
    }
    fn wToWebStart(frame: Frame) V {
        defer Builtins.release(frame.args);
        const ctrl = Builtins.arg(frame.args, 0);
        const ns = frame.env[0].collection.node_stream.?;
        if (ns.errored != .undef) {
            if (ctrl.collection.web_stream.?.owner) |o| WebStreamOps.errorWritable(o.web_stream.?, ns.errored);
            return .undef;
        }
        const on_err = Callable.make(wToWebErrListener, 1, 0, &.{ctrl.read()});
        defer on_err.drop();
        ns.addListener("error", on_err, true);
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
        const ns = ns_col.node_stream.?;
        const p = Collection.makePromise();
        const settled = Collection.make(true, &.{boolean(false)});
        defer settled.drop();
        const on_fin = Callable.make(wToWebSettle, 1, 0, &.{ p.read(), settled.read() });
        const on_err = Callable.make(wToWebSettle, 1, 0, &.{ p.read(), settled.read() });
        const on_cls = Callable.make(wToWebSettle, 0, 0, &.{ p.read(), settled.read() });
        defer {
            on_fin.drop();
            on_err.drop();
            on_cls.drop();
        }
        ns.addListener("error", on_err, true);
        ns.addListener("close", on_cls, true);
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
        if (dst != .collection or dst.collection.kind != .node_stream or !dst.collection.node_stream.?.isWritable()) {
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
        if (frame.env.len > 1) _ = WebStreamOps.releaseLock(frame.env[1].collection.web_stream.?);
        frame.env[0].callable.call(&.{}).drop();
        return .undef;
    }
    fn wFromWebErr(frame: Frame) V {
        defer frame.releaseExtra(1);
        const err = Builtins.arg(frame.args, 0);
        if (frame.env.len > 1) _ = WebStreamOps.releaseLock(frame.env[1].collection.web_stream.?);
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
        const w = frame.env[0].collection.web_stream.?;
        if (w.owner != null) _ = WebStreamOps.releaseLock(w);
        return .undef;
    }
    fn writableFromWeb(args: []const V) V {
        if (!use_arc) fail("node:stream requires ARC");
        defer Builtins.release(args);
        const dst = Builtins.arg(args, 0);
        if (dst != .collection or dst.collection.kind != .web_stream or dst.collection.web_stream.?.kind != .writable) {
            return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"writableStream\" argument must be an instance of WritableStream");
        }
        const writer_v = WebStreamOps.acquireLock(dst.collection, true);
        if (pending != null) {
            writer_v.drop();
            return .undef;
        }
        defer writer_v.drop();
        const s = allocator.create(NodeStreamObj) catch @panic("out of memory");
        s.* = .{ .role = .writable };
        if (!NodeStream.applyOptions(s, Builtins.arg(args, 1), false)) {
            _ = WebStreamOps.releaseLock(writer_v.collection.web_stream.?);
            s.clearCallbacks();
            allocator.destroy(s);
            return .undef;
        }
        s.write_hook = Callable.make(wFromWebWrite, 3, 0, &.{writer_v.read()});
        s.final_hook = Callable.make(wFromWebFinal, 1, 0, &.{writer_v.read()});
        const on_close = Callable.make(wFromWebClose, 0, 0, &.{writer_v.read()});
        defer on_close.drop();
        s.addListener("close", on_close, true);
        StreamRuntime.all_streams.append(allocator, s) catch @panic("out of memory");
        return Collection.makeNodeStream(s);
    }
};
