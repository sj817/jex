// Native node:stream async runtime, readable/writable/transform ops, pipeline, and finished.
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
const NodeStream = _zls.NodeStream;
const NodeStreamIo = _zls.NodeStreamIo;
const NodeStreamObj = _zls.NodeStreamObj;
const PromiseBuiltin = _zls.PromiseBuiltin;
const RtHelpers = _zls.RtHelpers;
const StreamBp = _zls.StreamBp;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const StreamRuntime = struct {
    const Kind = enum { drain, end_readable, finalize_writable, emit_drain, emit_error, emit_close, callback };
    const Task = struct {
        kind: Kind,
        target: V,
        arg: V = .undef,
        has_arg: bool = false,
        fn deinit(self: Task) void {
            self.target.drop();
            self.arg.drop();
        }
    };

    var all_streams: std.ArrayList(*NodeStreamObj) = .empty;
    var pending_tasks: std.ArrayList(Task) = .empty;

    fn schedule(task: Task) void {
        pending_tasks.append(allocator, task) catch @panic("out of memory");
    }
    fn scheduleCol(kind: Kind, col: *Collection) void {
        schedule(.{ .kind = kind, .target = col.read() });
    }
    fn scheduleCb(cb: V, arg0: ?V) void {
        schedule(.{ .kind = .callback, .target = cb.read(), .arg = arg0 orelse .undef, .has_arg = arg0 != null });
    }
    fn hasActive() bool {
        return pending_tasks.items.len > 0;
    }
    fn runTask(task: Task) void {
        defer task.deinit();
        switch (task.kind) {
            .drain => {
                task.target.asCol().data.node_stream.?.read_scheduled = false;
                NodeStreamOps.drainReadable(task.target.asCol());
            },
            .end_readable => NodeStreamOps.emitReadableEnd(task.target.asCol()),
            .finalize_writable => NodeStreamOps.finalizeWritable(task.target.asCol()),
            .emit_drain => StreamBp.emitWritableDrain(task.target.asCol()),
            .emit_error => _ = NodeStream.emitInternal(task.target.asCol(), "error", &.{task.arg}),
            .emit_close => {
                const s = task.target.asCol().data.node_stream.?;
                if (s.closed) return;
                StreamBp.onStreamClosed(s);
                if (s.emit_close) {
                    s.closed = true;
                    _ = NodeStream.emitInternal(task.target.asCol(), "close", &.{});
                }
                s.clearListenersAndHooks();
            },
            .callback => if (task.has_arg) task.target.asCall().call(&.{task.arg.read()}).drop() else task.target.asCall().call(&.{}).drop(),
        }
    }
    fn poll() bool {
        if (pending_tasks.items.len == 0) return false;
        var batch = pending_tasks;
        pending_tasks = .empty;
        defer batch.deinit(allocator);
        for (batch.items) |t| {
            if (pending != null) {
                t.deinit();
                continue;
            }
            runTask(t);
            if (pending == null) Microtasks.drainTick();
        }
        return true;
    }
    fn cleanup() void {
        StreamBp.cleanup();
        var tasks = pending_tasks;
        pending_tasks = .empty;
        for (tasks.items) |t| t.deinit();
        tasks.deinit(allocator);
        while (all_streams.items.len > 0) all_streams.pop().?.clearCallbacks();
        all_streams.deinit(allocator);
        all_streams = .empty;
    }
};

pub const NodeStreamOps = struct {
    const eq = std.mem.eql;

    fn emitReadableEnd(col: *Collection) void {
        const s = col.data.node_stream.?;
        if (s.end_emitted or s.destroyed) return;
        s.readable_ended = true;
        s.end_emitted = true;
        s.flowing = false;
        var saved_dests = s.pipe_dests;
        var saved_flags = s.pipe_end_flags;
        s.pipe_dests = .empty;
        s.pipe_end_flags = .empty;
        defer saved_dests.deinit(allocator);
        defer saved_flags.deinit(allocator);
        _ = NodeStream.emitInternal(col, "end", &.{});
        for (saved_dests.items, 0..) |dest, idx| {
            defer dest.drop();
            const should_end = if (idx < saved_flags.items.len) saved_flags.items[idx] else true;
            if (should_end and pending == null) NodeStreamIo.pipeEndDest(dest);
        }
        if (pending == null and (!s.isWritable() or s.finish_emitted)) NodeStream.scheduleClose(col);
    }
    fn drainReadable(col: *Collection) void {
        const s = col.data.node_stream.?;
        while (s.flowing and !s.paused and !s.pipe_paused and !s.destroyed and pending == null) {
            if (s.read_queue.items.len == 0 and !s.push_eof and s.read_hook.isCall() and !s.in_read) {
                s.in_read = true;
                NodeStream.callHook(s.read_hook.asCall(), col, &.{Builtins.size(s.readable_hwm)}).drop();
                s.in_read = false;
                if (NodeStream.catchToDestroy(col) or s.destroyed or !s.flowing or s.paused or s.pipe_paused) return;
            }
            if (s.read_queue.items.len > 0) {
                const chunk = NodeStream.formatOutChunk(s, s.read_queue.orderedRemove(0));
                defer chunk.drop();
                const dest_snap = allocator.alloc(*Collection, s.pipe_dests.items.len) catch @panic("out of memory");
                defer allocator.free(dest_snap);
                for (s.pipe_dests.items, 0..) |d, i| dest_snap[i] = d.read().asCol();
                defer for (dest_snap) |d| d.drop();
                _ = NodeStream.emitInternal(col, "data", &.{chunk});
                if (!s.destroyed and pending == null) {
                    for (dest_snap) |dest| StreamBp.pipeWriteDest(col, dest, chunk);
                }
            } else if (s.push_eof) {
                emitReadableEnd(col);
                break;
            } else break;
        }
    }
    fn pipeInternal(src_col: *Collection, dest_col: *Collection, end_on_eof: bool) void {
        const s = src_col.data.node_stream.?;
        NodeStreamIo.pipeEmitDest(dest_col, "pipe", src_col);
        if (pending != null) return;
        if (s.readable_ended) {
            if (end_on_eof) NodeStreamIo.pipeEndDest(dest_col);
            return;
        }
        s.pipe_dests.append(allocator, dest_col.read().asCol()) catch @panic("out of memory");
        s.pipe_end_flags.append(allocator, end_on_eof) catch @panic("out of memory");
        if (!s.destroyed) {
            s.flowing = true;
            s.paused = false;
            NodeStream.scheduleDrain(src_col);
        }
    }
    fn scheduleUserCbs(user_cb: V, err_opt: ?V) void {
        if (user_cb.isCall()) {
            StreamRuntime.scheduleCb(user_cb, if (err_opt) |e| e.read() else null);
        } else if (user_cb.isCol() and user_cb.asCol().kind == .array) {
            for (user_cb.asCol().items) |item| if (item.isCall()) {
                StreamRuntime.scheduleCb(item, if (err_opt) |e| e.read() else null);
            };
        }
    }
    fn hookCallbackFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const slot = StreamBp.takeHook(@intFromFloat(frame.env[0].asNum())) orelse return .undef;
        defer slot.deinit();
        const col = slot.col;
        const s = col.data.node_stream.?;
        if (!slot.is_fin) {
            s.pending_writes -|= 1;
            s.in_flight_size -|= slot.size;
        }
        const err_v = Builtins.arg(frame.args, 0);
        if (!err_v.isUndef() and !err_v.isNil()) {
            NodeStream.destroyInternal(col, err_v);
            scheduleUserCbs(slot.user_cb, err_v);
            return .undef;
        }
        if (slot.is_xform) {
            const data_v = Builtins.arg(frame.args, 1);
            if (!data_v.isUndef() and !data_v.isNil()) {
                _ = NodeStream.pushInternal(col, data_v, .undef);
                if (pending != null) {
                    const perr = Flow.caught();
                    defer perr.drop();
                    NodeStream.destroyInternal(col, perr);
                    scheduleUserCbs(slot.user_cb, perr);
                    return .undef;
                }
            }
        }
        if (slot.is_fin) completeWritableFinish(col) else {
            scheduleUserCbs(slot.user_cb, null);
            pumpWriteQueue(col);
        }
        return .undef;
    }
    fn runWriteHook(col: *Collection, hook: Callable, call_args: []const V, cb_val: V, is_xform: bool, sz: usize) void {
        const s = col.data.node_stream.?;
        s.pending_writes += 1;
        s.in_flight_size += sz;
        const id = StreamBp.registerHook(col, cb_val, is_xform, false, sz);
        var full: [3]V = undefined;
        for (call_args, 0..) |a, i| full[i] = a;
        full[call_args.len] = Callable.make(hookCallbackFn, 2, 0, &.{num(@floatFromInt(id))});
        NodeStream.callHook(hook, col, full[0 .. call_args.len + 1]).drop();
        if (pending != null) if (StreamBp.takeHook(id)) |sl| {
            sl.deinit();
            s.pending_writes -|= 1;
            s.in_flight_size -|= sz;
        };
    }
    fn dispatchWriteReq(col: *Collection, req: NodeStreamObj.WriteReq) void {
        const s = col.data.node_stream.?;
        const is_xform = s.role == .transform and s.transform_hook.isCall();
        const hook: ?Callable = if (is_xform) s.transform_hook.asCall() else if ((s.role == .writable or s.role == .duplex) and s.write_hook.isCall()) s.write_hook.asCall() else null;
        if (hook) |h| return runWriteHook(col, h, &.{ req.chunk, str(NodeStream.encName(req.enc)) }, req.cb orelse .undef, is_xform, req.size);
        defer req.chunk.drop();
        defer if (req.cb) |cb| cb.drop();
        if (s.role == .passthrough or s.role == .transform) {
            _ = NodeStream.pushInternal(col, req.chunk, .undef);
            if (pending != null) return;
        }
        if (req.cb) |cb| StreamRuntime.scheduleCb(cb, null);
    }
    fn dispatchWritev(col: *Collection) void {
        const s = col.data.node_stream.?;
        var batch = s.write_queue;
        s.write_queue = .empty;
        defer batch.deinit(allocator);
        const items = allocator.alloc(V, batch.items.len) catch @panic("out of memory");
        defer allocator.free(items);
        var cbs: std.ArrayList(V) = .empty;
        defer cbs.deinit(allocator);
        var batch_size: usize = 0;
        for (batch.items, 0..) |req, idx| {
            batch_size += req.size;
            items[idx] = Collection.make(false, &.{ str("chunk"), req.chunk, str("encoding"), str(NodeStream.encName(req.enc)) });
            if (req.cb) |cb| cbs.append(allocator, cb) catch @panic("out of memory");
        }
        const cb_arr = if (cbs.items.len > 0) Collection.make(true, cbs.items) else V.undef;
        runWriteHook(col, s.writev_hook.asCall(), &.{Collection.make(true, items)}, cb_arr, false, batch_size);
    }
    fn pumpWriteQueue(col: *Collection) void {
        const s = col.data.node_stream.?;
        if (s.in_write_pump) return;
        s.in_write_pump = true;
        defer s.in_write_pump = false;
        while (s.pending_writes == 0 and s.write_queue.items.len > 0 and !s.destroyed and pending == null) {
            const can_wv = (s.role == .writable or s.role == .duplex) and s.writev_hook.isCall();
            if (can_wv and (s.write_queue.items.len > 1 or !s.write_hook.isCall())) {
                dispatchWritev(col);
            } else {
                dispatchWriteReq(col, s.write_queue.orderedRemove(0));
            }
        }
        StreamBp.afterWritePump(col);
    }
    fn flushCork(col: *Collection) void {
        const s = col.data.node_stream.?;
        if (s.cork_queue.items.len > 0) {
            s.write_queue.appendSlice(allocator, s.cork_queue.items) catch @panic("out of memory");
            s.cork_queue.clearRetainingCapacity();
        }
        pumpWriteQueue(col);
    }
    fn reportWriteErr(col: *Collection, cb: ?V, code: []const u8, msg: []const u8) V {
        const s = col.data.node_stream.?;
        if (s.hasListener("error") or cb != null) {
            const err = NodeStream.makeCodeError("Error", code, msg);
            defer err.drop();
            if (cb) |f| StreamRuntime.scheduleCb(f, err.read());
            if (s.hasListener("error")) StreamRuntime.schedule(.{ .kind = .emit_error, .target = col.read(), .arg = err.read() });
            return boolean(false);
        }
        return RtHelpers.throwCodeError("Error", code, msg);
    }
    fn writeChunk(col: *Collection, chunk: V, enc_arg: V, cb: ?V) V {
        const s = col.data.node_stream.?;
        if (!s.isWritable()) return Flow.throwError("TypeError", "Stream is not writable");
        if (s.destroyed) return reportWriteErr(col, cb, "ERR_STREAM_DESTROYED", "Cannot call write after a stream was destroyed");
        if (s.writable_ended) return reportWriteErr(col, cb, "ERR_STREAM_WRITE_AFTER_END", "write after end");
        if (chunk.isNil()) return RtHelpers.throwCodeError("TypeError", "ERR_STREAM_NULL_VALUES", "May not write null values to stream");
        if (chunk.isUndef()) return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"chunk\" argument must be of type string or an instance of Buffer or Uint8Array");
        const owned: NodeStream.ChunkBuf = if (s.writable_object_mode)
            .{ .val = chunk.read(), .enc = .utf8 }
        else
            NodeStream.toBufferChunk(chunk, enc_arg) orelse return .undef;
        const req = NodeStreamObj.WriteReq{ .chunk = owned.val, .enc = owned.enc, .cb = if (cb) |f| f.read() else null, .size = StreamBp.chunkSize(s.writable_object_mode, owned.val) };
        if (s.corked > 0) s.cork_queue.append(allocator, req) catch @panic("out of memory") else {
            s.write_queue.append(allocator, req) catch @panic("out of memory");
            pumpWriteQueue(col);
        }
        return StreamBp.finishWriteChunk(col);
    }
    fn completeWritableFinish(col: *Collection) void {
        const s = col.data.node_stream.?;
        if (s.destroyed or s.finish_emitted) return;
        if (s.role == .transform or s.role == .passthrough) s.push_eof = true;
        s.writable_finished = true;
        s.finish_emitted = true;
        _ = NodeStream.emitInternal(col, "finish", &.{});
        if (pending != null or s.destroyed) return;
        if ((s.role == .transform or s.role == .passthrough) and s.flowing and !s.paused and !s.end_emitted) NodeStream.scheduleDrain(col);
        if (!s.isReadable() or s.end_emitted) NodeStream.scheduleClose(col);
    }
    fn finalizeWritable(col: *Collection) void {
        const s = col.data.node_stream.?;
        if (s.destroyed or s.finish_emitted) return;
        const is_xform = s.role == .transform or s.role == .passthrough;
        const hook: ?Callable = if (is_xform and s.flush_hook.isCall()) s.flush_hook.asCall() else if (!is_xform and s.final_hook.isCall()) s.final_hook.asCall() else null;
        if (hook) |h| {
            const id = StreamBp.registerHook(col, .undef, is_xform, true, 0);
            NodeStream.callHook(h, col, &.{Callable.make(hookCallbackFn, 2, 0, &.{num(@floatFromInt(id))})}).drop();
            if (pending != null) if (StreamBp.takeHook(id)) |sl| sl.deinit();
            _ = NodeStream.catchToDestroy(col);
            return;
        }
        completeWritableFinish(col);
    }
    fn endOp(col: *Collection, args: []const V) V {
        const s = col.data.node_stream.?;
        if (!s.isWritable()) return Flow.throwError("TypeError", "Stream is not writable");
        const w = RtHelpers.parseWriteArgs(args, true);
        if (s.destroyed) {
            if (w.cb) |cb| StreamRuntime.scheduleCb(cb, NodeStream.makeCodeError("Error", "ERR_STREAM_DESTROYED", "Cannot call end after a stream was destroyed"));
            return col.read();
        }
        if (s.writable_ended) {
            if (w.cb) |cb| {
                if (s.finish_emitted) StreamRuntime.scheduleCb(cb, null) else s.addListener("finish", cb, true);
            }
            return col.read();
        }
        if (!w.chunk.isUndef() and !w.chunk.isNil()) {
            _ = writeChunk(col, w.chunk, w.enc, null);
            if (pending != null) return .undef;
        }
        s.writable_ended = true;
        s.need_drain = false;
        if (w.cb) |cb| s.addListener("finish", cb, true);
        if (s.corked > 0 or s.cork_queue.items.len > 0) {
            s.corked = 0;
            flushCork(col);
        } else {
            pumpWriteQueue(col);
        }
        return col.read();
    }
    fn method(comptime name: []const u8, base: V, args: []const V) V {
        if (comptime eq(u8, name, "on") or eq(u8, name, "addListener") or eq(u8, name, "once") or eq(u8, name, "prependListener") or eq(u8, name, "prependOnceListener") or eq(u8, name, "off") or eq(u8, name, "removeListener") or eq(u8, name, "removeAllListeners") or eq(u8, name, "listenerCount") or eq(u8, name, "listeners") or eq(u8, name, "rawListeners") or eq(u8, name, "eventNames") or eq(u8, name, "emit")) return NodeStream.listenerOp(name, base, args);
        if (comptime eq(u8, name, "setEncoding")) {
            const s = base.asCol().data.node_stream.?;
            const arg0 = Builtins.arg(args, 0);
            s.encoding = if (arg0.isNil()) null else (BufferBuiltin.parseEncoding(arg0) orelse return RtHelpers.throwCodeError("TypeError", "ERR_UNKNOWN_ENCODING", "Unknown encoding"));
            return base.read();
        }
        if (comptime eq(u8, name, "push")) return NodeStream.pushInternal(base.asCol(), Builtins.arg(args, 0), Builtins.arg(args, 1));
        if (comptime eq(u8, name, "read")) return NodeStream.readOp(base.asCol(), args);
        if (comptime eq(u8, name, "isPaused")) return boolean(base.asCol().data.node_stream.?.paused);
        if (comptime eq(u8, name, "pause") or eq(u8, name, "resume")) {
            const resuming = comptime eq(u8, name, "resume");
            const s = base.asCol().data.node_stream.?;
            s.paused = !resuming;
            s.flowing = resuming;
            if (resuming) s.pipe_paused = false;
            if (resuming) NodeStream.scheduleDrain(base.asCol());
            return base.read();
        }
        if (comptime eq(u8, name, "pipe")) return NodeStream.pipeOp(base, args);
        if (comptime eq(u8, name, "unpipe")) return NodeStream.unpipeOp(base, args);
        if (comptime eq(u8, name, "write")) {
            const w = RtHelpers.parseWriteArgs(args, false);
            return writeChunk(base.asCol(), w.chunk, w.enc, w.cb);
        }
        if (comptime eq(u8, name, "cork")) {
            const s = base.asCol().data.node_stream.?;
            if (!s.isWritable()) return Flow.throwError("TypeError", "Stream is not writable");
            s.corked += 1;
            return .undef;
        }
        if (comptime eq(u8, name, "uncork")) {
            const s = base.asCol().data.node_stream.?;
            if (!s.isWritable()) return Flow.throwError("TypeError", "Stream is not writable");
            if (s.corked > 0) {
                s.corked -= 1;
                if (s.corked == 0) flushCork(base.asCol());
            }
            return .undef;
        }
        if (comptime eq(u8, name, "end")) return endOp(base.asCol(), args);
        if (comptime eq(u8, name, "destroy")) {
            NodeStream.destroyInternal(base.asCol(), Builtins.arg(args, 0));
            return base.read();
        }
        fail("unsupported stream method");
    }
};

pub const StreamPipeline = struct {
    fn prematureOrErr(s: *const NodeStreamObj) V {
        return if (!s.errored.isUndef()) s.errored.read() else NodeStream.makeCodeError("Error", "ERR_STREAM_PREMATURE_CLOSE", "Premature close");
    }
    fn addOnce(s: *NodeStreamObj, ev: []const u8, code: *const fn (Frame) V, arity: usize, env: []const V) void {
        const f = Callable.make(code, arity, 0, env);
        defer f.drop();
        s.addListener(ev, f, true);
    }
    fn settleCommon(st: *Collection, err_opt: ?V, destroy_all: bool) void {
        if (st.items[0].asBool()) {
            if (err_opt) |e| e.drop();
            return;
        }
        st.items[0] = boolean(true);
        const target = st.items[1];
        const payload = st.items[3];
        st.items[1] = .undef;
        st.items[3] = .undef;
        defer target.drop();
        defer payload.drop();
        const is_promise = st.items[2].asBool();
        if (err_opt) |err| {
            if (destroy_all and payload.isCol() and payload.asCol().kind == .array) {
                for (payload.asCol().items) |sv| NodeStream.destroyInternal(sv.asCol(), .undef);
            }
            if (is_promise) PromiseBuiltin.rejectPromise(target.asCol(), err) else target.asCall().call(&.{err}).drop();
            return;
        }
        if (is_promise) PromiseBuiltin.resolvePromise(target.asCol(), .undef) else target.asCall().call(&.{.nil}).drop();
    }
    fn sharedErrFn(frame: Frame) V {
        defer frame.releaseExtra(1);
        const ev = Builtins.arg(frame.args, 0);
        settleCommon(frame.env[0].asCol(), if (ev.isUndef() or ev.isNil()) Flow.makeNamedError("Error", str("Stream error")) else ev, frame.env[1].asBool());
        return .undef;
    }
    fn pipeDoneFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        settleCommon(frame.env[0].asCol(), null, true);
        return .undef;
    }
    fn pipeCloseFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const st = frame.env[0].asCol();
        if (st.items[0].asBool()) return .undef;
        const idx: usize = @intFromFloat(frame.env[1].asNum());
        const s = st.items[3].asCol().items[idx].asCol().data.node_stream.?;
        if (frame.env[2].asBool()) {
            settleCommon(st, if (if (s.isWritable()) s.writable_finished else s.readable_ended) null else prematureOrErr(s), true);
            return .undef;
        }
        if (s.destroyed and !(s.readable_ended and (!s.isWritable() or s.writable_finished))) settleCommon(st, prematureOrErr(s), true);
        return .undef;
    }
    fn rejectOrThrow(is_promise: bool, code: []const u8, msg: []const u8) V {
        if (is_promise) {
            const p = Collection.makePromise();
            PromiseBuiltin.rejectPromise(p.asCol(), NodeStream.makeCodeError("TypeError", code, msg));
            return p;
        }
        return RtHelpers.throwCodeError("TypeError", code, msg);
    }
    fn settleImmediate(is_promise: bool, cb_opt: ?V, err_opt: ?V, ret_val: V) V {
        if (is_promise) {
            ret_val.drop();
            const p = Collection.makePromise();
            if (err_opt) |err| PromiseBuiltin.rejectPromise(p.asCol(), err) else PromiseBuiltin.resolvePromise(p.asCol(), .undef);
            return p;
        }
        StreamRuntime.scheduleCb(cb_opt.?, err_opt orelse .nil);
        return ret_val;
    }
    fn pipeline(args: []const V, is_promise: bool) V {
        if (!use_arc) fail("node:stream requires ARC");
        defer Builtins.release(args);
        var cb_opt: ?V = null;
        var list: []const V = args;
        if (!is_promise) {
            if (args.len < 2 or !args[args.len - 1].isCall()) return rejectOrThrow(false, "ERR_INVALID_ARG_TYPE", "The \"callback\" argument must be of type function");
            cb_opt = args[args.len - 1];
            list = args[0 .. args.len - 1];
        }
        if (list.len == 1 and list[0].isCol() and list[0].asCol().kind == .array) list = list[0].asCol().items;
        if (list.len < 2) return rejectOrThrow(is_promise, "ERR_MISSING_ARGS", "Pipeline requires at least 2 streams");
        for (list, 0..) |sv, idx| {
            if (!sv.isCol() or sv.asCol().kind != .node_stream) return rejectOrThrow(is_promise, "ERR_INVALID_ARG_TYPE", "Pipeline arguments must be streams");
            const ns = sv.asCol().data.node_stream.?;
            if (idx + 1 < list.len and !ns.isReadable()) return rejectOrThrow(is_promise, "ERR_INVALID_ARG_TYPE", "Pipeline source stream must be readable");
            if (idx > 0 and !ns.isWritable()) return rejectOrThrow(is_promise, "ERR_INVALID_ARG_TYPE", "Pipeline destination stream must be writable");
        }
        for (list) |sv| {
            const ns = sv.asCol().data.node_stream.?;
            if (!ns.errored.isUndef() or ns.destroyed) {
                const err = prematureOrErr(ns);
                for (list) |ov| NodeStream.destroyInternal(ov.asCol(), .undef);
                return settleImmediate(is_promise, cb_opt, err, list[list.len - 1].read());
            }
        }
        const target = if (is_promise) Collection.makePromise() else cb_opt.?.read();
        const arr_buf = allocator.alloc(V, list.len) catch @panic("out of memory");
        defer allocator.free(arr_buf);
        for (list, 0..) |sv, idx| arr_buf[idx] = sv.read();
        const st = Collection.make(true, &.{ boolean(false), target.read(), boolean(is_promise), Collection.make(true, arr_buf) });
        defer st.drop();
        for (list, 0..) |sv, idx| {
            const is_last = idx + 1 == list.len;
            const ns = sv.asCol().data.node_stream.?;
            addOnce(ns, "error", sharedErrFn, 1, &.{ st.read(), boolean(true) });
            addOnce(ns, "close", pipeCloseFn, 0, &.{ st.read(), Builtins.size(idx), boolean(is_last) });
            if (is_last and (!ns.emit_close or (ns.isWritable() and ns.isReadable()))) {
                addOnce(ns, if (ns.isWritable()) "finish" else "end", pipeDoneFn, 0, &.{st.read()});
            }
        }
        var i: usize = 0;
        while (i + 1 < list.len) : (i += 1) NodeStreamOps.pipeInternal(list[i].asCol(), list[i + 1].asCol(), true);
        if (is_promise) return target;
        target.drop();
        return list[list.len - 1].read();
    }
    fn finSideDoneFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const st = frame.env[0].asCol();
        if (st.items[0].asBool()) return .undef;
        const s = st.items[3].asCol().data.node_stream.?;
        const check_r = st.items[4].asBool();
        const check_w = st.items[5].asBool();
        if ((check_r and !s.readable_ended) or (check_w and !s.writable_finished)) return .undef;
        const wait_close = s.emit_close and (!s.isReadable() or !s.isWritable() or (check_r and check_w));
        if (!wait_close or s.closed) settleCommon(st, null, false);
        return .undef;
    }
    fn finCloseFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const st = frame.env[0].asCol();
        if (st.items[0].asBool()) return .undef;
        const s = st.items[3].asCol().data.node_stream.?;
        const ok = (!st.items[4].asBool() or s.readable_ended) and (!st.items[5].asBool() or s.writable_finished);
        const err_opt: ?V = if (st.items[6].asBool() and !s.errored.isUndef()) s.errored.read() else if (ok) null else NodeStream.makeCodeError("Error", "ERR_STREAM_PREMATURE_CLOSE", "Premature close");
        settleCommon(st, err_opt, false);
        return .undef;
    }
    fn finCleanupFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        if (frame.env.len == 0 or frame.env[0].asCol().items[0].asBool()) return .undef;
        const st = frame.env[0].asCol();
        st.items[0] = boolean(true);
        st.items[1].replace(.undef);
        st.items[3].replace(.undef);
        return .undef;
    }
    fn finished(args: []const V, is_promise: bool) V {
        if (!use_arc) fail("node:stream requires ARC");
        defer Builtins.release(args);
        const sv = Builtins.arg(args, 0);
        const opt_v: V = if (is_promise) Builtins.arg(args, 1) else if (args.len >= 3) args[1] else .undef;
        const cb_opt: ?V = if (is_promise) null else if (args.len >= 3) args[2] else if (args.len == 2) args[1] else null;
        if (!is_promise and (cb_opt == null or !cb_opt.?.isCall())) return rejectOrThrow(false, "ERR_INVALID_ARG_TYPE", "The \"callback\" argument must be of type function");
        if (!sv.isCol() or sv.asCol().kind != .node_stream) return rejectOrThrow(is_promise, "ERR_INVALID_ARG_TYPE", "The \"stream\" argument must be a stream");
        const s = sv.asCol().data.node_stream.?;
        const check_r = NodeStream.optBool(opt_v, "readable", s.isReadable());
        const check_w = NodeStream.optBool(opt_v, "writable", s.isWritable());
        const check_err = NodeStream.optBool(opt_v, "error", true);
        const noop: V = if (is_promise) .undef else .{ .callable = .{ .code = finCleanupFn, .arity = 0, .named = 0, .env = null } };
        if (check_err and !s.errored.isUndef()) return settleImmediate(is_promise, cb_opt, s.errored.read(), noop);
        const wait_close = s.emit_close and (!s.isReadable() or !s.isWritable() or (check_r and check_w));
        if ((!check_r or s.readable_ended) and (!check_w or s.writable_finished) and (!wait_close or s.closed)) return settleImmediate(is_promise, cb_opt, null, noop);
        if (s.closed or s.destroyed) return settleImmediate(is_promise, cb_opt, NodeStream.makeCodeError("Error", "ERR_STREAM_PREMATURE_CLOSE", "Premature close"), noop);
        noop.drop();
        const target = if (is_promise) Collection.makePromise() else cb_opt.?.read();
        const st = Collection.make(true, &.{ boolean(false), target.read(), boolean(is_promise), sv.read(), boolean(check_r), boolean(check_w), boolean(check_err) });
        defer st.drop();
        if (check_err) addOnce(s, "error", sharedErrFn, 1, &.{ st.read(), boolean(false) });
        if (check_w) addOnce(s, "finish", finSideDoneFn, 0, &.{st.read()});
        if (check_r) addOnce(s, "end", finSideDoneFn, 0, &.{st.read()});
        addOnce(s, "close", finCloseFn, 0, &.{st.read()});
        if (is_promise) return target;
        target.drop();
        return Callable.make(finCleanupFn, 0, 0, &.{st.read()});
    }
};
