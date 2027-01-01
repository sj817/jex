// Node.js stream *.fromWeb and Duplex.from interoperability helpers.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const use_arc = _zls.use_arc;
const AsyncIterOps = _zls.AsyncIterOps;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const Frame = _zls.Frame;
const Iterator = _zls.Iterator;
const NodeStream = _zls.NodeStream;
const NodeStreamExtra = _zls.NodeStreamExtra;
const NodeStreamObj = _zls.NodeStreamObj;
const RtHelpers = _zls.RtHelpers;
const StreamPipeline = _zls.StreamPipeline;
const StreamRuntime = _zls.StreamRuntime;
const StreamWebInterop = _zls.StreamWebInterop;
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
pub const StreamFromWeb = struct {
    const isAsyncIterable = StreamWebInterop.isAsyncIterable;
    const fromAsyncStep = StreamWebInterop.fromAsyncStep;
    const fromAsyncWithRole = StreamWebInterop.fromAsyncWithRole;
    const readableFromAsyncOpts = StreamWebInterop.readableFromAsyncOpts;
    const isReadable = StreamWebInterop.isReadable;
    const isWritable = StreamWebInterop.isWritable;

    fn readableFromWeb(args: []const V) V {
        if (!use_arc) fail("node:stream requires ARC");
        defer Builtins.release(args);
        const src = Builtins.arg(args, 0);
        if (!src.isCol() or src.asCol().kind != .web_stream or
            src.asCol().data.web_stream.?.kind != .readable)
        {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"readableStream\" argument must be an instance of ReadableStream",
            );
        }

        return readableFromAsyncOpts(src, Builtins.arg(args, 1), false);
    }

    fn wFromWebOk(frame: Frame) V {
        defer Builtins.release(frame.args);
        if (frame.env.len > 1) _ = WebStreamOps.releaseLock(frame.env[1].asCol().data.web_stream.?);
        frame.env[0].asCall().call(&.{}).drop();
        return .undef;
    }

    fn wFromWebErr(frame: Frame) V {
        defer frame.releaseExtra(1);
        const err = Builtins.arg(frame.args, 0);
        if (frame.env.len > 1) _ = WebStreamOps.releaseLock(frame.env[1].asCol().data.web_stream.?);
        frame.env[0].asCall().call(&.{err}).drop();
        return .undef;
    }

    fn wFromWebWrite(frame: Frame) V {
        defer Builtins.release(frame.args);
        const p = WebStreamOps.writerWrite(frame.env[0].asCol(), Builtins.arg(frame.args, 0));
        defer p.drop();
        WebStreams.attach2(p.asCol(), wFromWebOk, wFromWebErr, &.{Builtins.arg(frame.args, 2)});
        return .undef;
    }

    fn wFromWebFinal(frame: Frame) V {
        defer Builtins.release(frame.args);
        const writer_v = frame.env[0];
        const p = WebStreamOps.closeDispatch(writer_v.asCol());
        defer p.drop();
        WebStreams.attach2(p.asCol(), wFromWebOk, wFromWebErr, &.{ Builtins.arg(frame.args, 0), writer_v });
        return .undef;
    }

    fn wFromWebClose(frame: Frame) V {
        defer Builtins.release(frame.args);
        const w = frame.env[0].asCol().data.web_stream.?;
        if (w.owner != null) _ = WebStreamOps.releaseLock(w);
        return .undef;
    }

    fn addListener(
        ns: *NodeStreamObj,
        ev: []const u8,
        code: *const fn (Frame) V,
        arity: usize,
        once: bool,
        env: []const V,
    ) void {
        const f = Callable.make(code, arity, 0, env);
        defer f.drop();
        ns.addListener(ev, f, once);
    }

    fn isWebKind(v: V, kind: WebStreamObj.Kind) bool {
        return v.isCol() and v.asCol().kind == .web_stream and v.asCol().data.web_stream.?.kind == kind;
    }

    fn isNodeRole(v: V, want_read: bool) bool {
        return v.isCol() and v.asCol().kind == .node_stream and (if (want_read)
            v.asCol().data.node_stream.?.isReadable()
        else
            v.asCol().data.node_stream.?.isWritable());
    }

    fn openWebWritable(role: NodeStreamObj.Role, w_v: V, r_v: ?V, opt: V) V {
        const writer_v = WebStreamOps.acquireLock(w_v.asCol(), true);
        if (pending != null) {
            writer_v.drop();
            return .undef;
        }

        defer writer_v.drop();
        const s = allocator.create(NodeStreamObj) catch @panic("out of memory");
        s.* = .{ .role = role };
        const ok = NodeStream.applyOptions(s, opt, false);
        const iter_opt: ?V = if (ok)
            (if (r_v) |rv|
                AsyncIterOps.init(rv.read())
            else
                null)
        else
            null;
        if (!ok or pending != null) {
            if (iter_opt) |it| it.drop();
            _ = WebStreamOps.releaseLock(writer_v.asCol().data.web_stream.?);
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
            fromAsyncStep(st.asCol());
        }

        return out_v;
    }

    fn writableFromWeb(args: []const V) V {
        if (!use_arc) fail("node:stream requires ARC");
        defer Builtins.release(args);
        const dst = Builtins.arg(args, 0);
        if (!isWebKind(dst, .writable)) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"writableStream\" argument must be an instance of WritableStream",
            );
        }

        return openWebWritable(.writable, dst, null, Builtins.arg(args, 1));
    }

    fn duplexFromWeb(args: []const V) V {
        if (!use_arc) fail("node:stream requires ARC");
        defer Builtins.release(args);
        const pair = Builtins.arg(args, 0);
        const is_xform = isWebKind(pair, .transform) or isWebKind(pair, .compression) or
            isWebKind(pair, .decompression);
        if (!pair.isCol() or (pair.asCol().kind != .object and !is_xform)) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"pair\" argument must be an object with readable and writable properties",
            );
        }

        const r_v = Collection.getBorrowed(pair, str("readable"));
        defer r_v.drop();
        if (pending != null) return .undef;
        const w_v = Collection.getBorrowed(pair, str("writable"));
        defer w_v.drop();
        if (pending != null) return .undef;
        if (!isWebKind(r_v, .readable)) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"pair.readable\" property must be an instance of ReadableStream",
            );
        }

        if (!isWebKind(w_v, .writable)) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"pair.writable\" property must be an instance of WritableStream",
            );
        }

        return openWebWritable(.duplex, w_v, r_v, Builtins.arg(args, 1));
    }

    fn bridgeNodePair(r_v: V, w_v: V) V {
        const outer = NodeStream.create(.duplex, &.{});
        const os = outer.asCol().data.node_stream.?;
        if (!r_v.isUndef()) {
            os.readable_object_mode = r_v.asCol().data.node_stream.?.readable_object_mode;
            os.encoding = r_v.asCol().data.node_stream.?.encoding;
        } else {
            os.readable_ended = true;
            os.end_emitted = true;
            os.push_eof = true;
        }

        if (!w_v.isUndef())
            os.writable_object_mode = w_v.asCol().data.node_stream.?.writable_object_mode
        else {
            os.writable_ended = true;
            os.writable_finished = true;
            os.finish_emitted = true;
        }

        os.object_mode = os.readable_object_mode and os.writable_object_mode;
        for ([_]V{ r_v, w_v }) |sv| if (!sv.isUndef()) {
            const ns = sv.asCol().data.node_stream.?;
            if (!ns.errored.isUndef() or ns.destroyed) {
                const err = StreamPipeline.prematureOrErr(ns);
                defer err.drop();
                if (!r_v.isUndef()) NodeStream.destroyInternal(r_v.asCol(), .undef);
                if (!w_v.isUndef()) NodeStream.destroyInternal(w_v.asCol(), .undef);
                NodeStream.destroyInternal(outer.asCol(), err);
                return outer;
            }
        };
        const same = !r_v.isUndef() and !w_v.isUndef() and r_v.asCol().id == w_v.asCol().id;
        const inner = if (!r_v.isUndef() and !w_v.isUndef() and !same)
            Collection.make(true, &.{ r_v.read(), w_v.read() })
        else if (!r_v.isUndef())
            Collection.make(true, &.{r_v.read()})
        else
            Collection.make(true, &.{w_v.read()});
        const st = Collection.make(true, &.{ boolean(false), w_v.read(), w_v.read(), outer.read(), inner });
        defer st.drop();
        addListener(os, "close", NodeStreamExtra.composeOuterCloseFn, 0, true, &.{st.read()});
        if (!w_v.isUndef()) {
            os.write_hook = Callable.make(NodeStreamExtra.composeWriteHook, 3, 0, &.{st.read()});
            os.final_hook = Callable.make(NodeStreamExtra.composeFinalHook, 1, 0, &.{st.read()});
            if (!same) {
                addListener(
                    w_v.asCol().data.node_stream.?,
                    "error",
                    NodeStreamExtra.composeErrFn,
                    1,
                    true,
                    &.{st.read()},
                );
            }
        }

        if (!r_v.isUndef()) {
            const rs = r_v.asCol().data.node_stream.?;
            addListener(rs, "data", NodeStreamExtra.composeDataFn, 1, false, &.{st.read()});
            addListener(rs, "end", NodeStreamExtra.composeEndFn, 0, true, &.{st.read()});
            addListener(rs, "error", NodeStreamExtra.composeErrFn, 1, true, &.{st.read()});
            rs.flowing = true;
            rs.paused = false;
            NodeStream.scheduleDrain(r_v.asCol());
            if (rs.readable_ended) _ = NodeStream.pushInternal(outer.asCol(), .nil, .undef);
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
        const has_r = !r_v.isUndef() and !r_v.isNil();
        const has_w = !w_v.isUndef() and !w_v.isNil();
        if (!has_r and !has_w) return null;
        if (has_r and !isWebKind(r_v, .readable) and !isNodeRole(r_v, true)) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"readable\" property must be a readable stream",
            );
        }

        if (has_w and !isWebKind(w_v, .writable) and !isNodeRole(w_v, false)) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"writable\" property must be a writable stream",
            );
        }

        if (has_r and has_w) {
            if (isWebKind(r_v, .readable) and isWebKind(w_v, .writable)) {
                return openWebWritable(.duplex, w_v, r_v, .undef);
            }

            if (isNodeRole(r_v, true) and isNodeRole(w_v, false)) {
                return bridgeNodePair(r_v, w_v);
            }

            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"body\" pair must contain valid readable and writable streams",
            );
        }

        if (has_r) {
            if (isWebKind(r_v, .readable)) {
                return fromAsyncWithRole(.duplex, r_v, .undef, false);
            } else {
                return bridgeNodePair(r_v, .undef);
            }
        }

        return if (isWebKind(w_v, .writable))
            openWebWritable(.duplex, w_v, null, .undef)
        else
            bridgeNodePair(.undef, w_v);
    }

    fn makeReadOnlyDuplex() *NodeStreamObj {
        const s = allocator.create(NodeStreamObj) catch @panic("out of memory");
        s.* = .{
            .role = .duplex,
            .object_mode = true,
            .readable_object_mode = true,
            .writable_object_mode = true,
            .push_eof = true,
            .writable_ended = true,
            .writable_finished = true,
            .finish_emitted = true,
        };
        return s;
    }

    fn duplexFrom(args: []const V) V {
        if (!use_arc) fail("node:stream requires ARC");
        defer Builtins.release(args);
        const src = Builtins.arg(args, 0);
        if (src.isCol() and src.asCol().kind == .node_stream) {
            const ns = src.asCol().data.node_stream.?;
            if (ns.matchesRole(.duplex)) return src.read();
            return if (ns.isReadable())
                bridgeNodePair(src, .undef)
            else
                bridgeNodePair(.undef, src);
        }

        if (src.isCol() and src.asCol().kind == .web_stream) {
            const ws = src.asCol().data.web_stream.?;
            if (ws.kind == .readable) return fromAsyncWithRole(.duplex, src, .undef, false);
            if (ws.kind == .writable) return openWebWritable(.duplex, src, null, .undef);
            if (ws.kind == .transform or ws.kind == .compression or ws.kind == .decompression) {
                return openWebWritable(
                    .duplex,
                    V.makeCol(ws.t_writable.?),
                    V.makeCol(ws.t_readable.?),
                    .undef,
                );
            }
        }

        if (src.isCol() and src.asCol().kind == .object) {
            if (duplexFromPairObj(src)) |res| return res;
        }

        if (src.isStr() or (src.isCol() and (src.asCol().kind == .bytes or
            src.asCol().kind == .typed_array)))
        {
            const s = makeReadOnlyDuplex();
            if (!src.isStr() or src.asStr().bytes.len > 0) {
                s.read_queue.append(allocator, src.read()) catch @panic("out of memory");
            }

            StreamRuntime.all_streams.append(allocator, s) catch @panic("out of memory");
            return Collection.makeNodeStream(s);
        }

        if (isAsyncIterable(src)) return fromAsyncWithRole(.duplex, src, .undef, true);
        if (Iterator.canIterate(src)) {
            const s = makeReadOnlyDuplex();
            var iter = Iterator.initBorrowed(src);
            defer iter.deinit();
            while (iter.next()) |item| {
                if (item.isNil()) {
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

        return RtHelpers.throwCodeError(
            "TypeError",
            "ERR_INVALID_ARG_TYPE",
            "The \"body\" argument must be a string, Buffer, Uint8Array, Iterable, AsyncIterable, or Stream",
        );
    }
};
