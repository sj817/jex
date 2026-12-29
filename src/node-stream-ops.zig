// Native node:stream async runtime, readable/writable/transform ops, pipeline, and finished.
const StreamRuntime = struct {
    const Kind = enum { drain, end_readable, finalize_writable, emit_error, emit_close, callback };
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
                task.target.collection.node_stream.?.read_scheduled = false;
                NodeStreamOps.drainReadable(task.target.collection);
            },
            .end_readable => NodeStreamOps.emitReadableEnd(task.target.collection),
            .finalize_writable => NodeStreamOps.finalizeWritable(task.target.collection),
            .emit_error => _ = NodeStream.emitInternal(task.target.collection, "error", &.{task.arg}),
            .emit_close => {
                const s = task.target.collection.node_stream.?;
                if (s.closed) return;
                if (s.emit_close) {
                    s.closed = true;
                    _ = NodeStream.emitInternal(task.target.collection, "close", &.{});
                }
                s.clearListenersAndHooks();
            },
            .callback => if (task.has_arg) task.target.callable.call(&.{task.arg.read()}).drop() else task.target.callable.call(&.{}).drop(),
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
        var tasks = pending_tasks;
        pending_tasks = .empty;
        for (tasks.items) |t| t.deinit();
        tasks.deinit(allocator);
        while (all_streams.items.len > 0) all_streams.pop().?.clearCallbacks();
        all_streams.deinit(allocator);
        all_streams = .empty;
    }
};

const NodeStreamOps = struct {
    const eq = std.mem.eql;

    fn emitReadableEnd(col: *Collection) void {
        const s = col.node_stream.?;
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
        const s = col.node_stream.?;
        while (s.flowing and !s.paused and !s.destroyed and pending == null) {
            if (s.read_queue.items.len == 0 and !s.push_eof and s.read_hook == .callable and !s.in_read) {
                s.in_read = true;
                NodeStream.callHook(s.read_hook.callable, col, &.{num(16384)}).drop();
                s.in_read = false;
                if (NodeStream.catchToDestroy(col) or s.destroyed or !s.flowing or s.paused) return;
            }
            if (s.read_queue.items.len > 0) {
                const chunk = NodeStream.formatOutChunk(s, s.read_queue.orderedRemove(0));
                defer chunk.drop();
                const dest_snap = allocator.alloc(*Collection, s.pipe_dests.items.len) catch @panic("out of memory");
                defer allocator.free(dest_snap);
                for (s.pipe_dests.items, 0..) |d, i| dest_snap[i] = d.read().collection;
                defer for (dest_snap) |d| d.drop();
                _ = NodeStream.emitInternal(col, "data", &.{chunk});
                if (!s.destroyed and pending == null) {
                    for (dest_snap) |dest| NodeStreamIo.pipeWriteDest(col, dest, chunk);
                }
            } else if (s.push_eof) {
                emitReadableEnd(col);
                break;
            } else break;
        }
    }
    fn pipeInternal(src_col: *Collection, dest_col: *Collection, end_on_eof: bool) void {
        const s = src_col.node_stream.?;
        NodeStreamIo.pipeEmitDest(dest_col, "pipe", src_col);
        if (pending != null) return;
        if (s.readable_ended) {
            if (end_on_eof) NodeStreamIo.pipeEndDest(dest_col);
            return;
        }
        s.pipe_dests.append(allocator, dest_col.read().collection) catch @panic("out of memory");
        s.pipe_end_flags.append(allocator, end_on_eof) catch @panic("out of memory");
        if (!s.destroyed) {
            s.flowing = true;
            s.paused = false;
            NodeStream.scheduleDrain(src_col);
        }
    }
    fn scheduleUserCbs(user_cb: V, err_opt: ?V) void {
        if (user_cb == .callable) {
            StreamRuntime.scheduleCb(user_cb, if (err_opt) |e| e.read() else null);
        } else if (user_cb == .collection and user_cb.collection.kind == .array) {
            for (user_cb.collection.items) |item| if (item == .callable) {
                StreamRuntime.scheduleCb(item, if (err_opt) |e| e.read() else null);
            };
        }
    }
    fn hookCallbackFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const st = frame.env[0].collection;
        if (st.items[0].boolean) return .undef;
        st.items[0] = boolean(true);
        const col_v = st.items[1];
        const user_cb = st.items[2];
        st.items[1] = .undef;
        st.items[2] = .undef;
        defer col_v.drop();
        defer user_cb.drop();
        const col = col_v.collection;
        const s = col.node_stream.?;
        const is_fin = st.items[4].boolean;
        if (!is_fin and s.pending_writes > 0) s.pending_writes -= 1;
        const err_v = Builtins.arg(frame.args, 0);
        if (err_v != .undef and err_v != .nil) {
            NodeStream.destroyInternal(col, err_v);
            scheduleUserCbs(user_cb, err_v);
            return .undef;
        }
        if (st.items[3].boolean) {
            const data_v = Builtins.arg(frame.args, 1);
            if (data_v != .undef and data_v != .nil) {
                _ = NodeStream.pushInternal(col, data_v, .undef);
                if (pending != null) {
                    const perr = Flow.caught();
                    defer perr.drop();
                    NodeStream.destroyInternal(col, perr);
                    scheduleUserCbs(user_cb, perr);
                    return .undef;
                }
            }
        }
        if (is_fin) completeWritableFinish(col) else {
            scheduleUserCbs(user_cb, null);
            pumpWriteQueue(col);
        }
        return .undef;
    }
    fn cancelHookState(st: *Collection) bool {
        if (st.items[0].boolean) return false;
        st.items[0] = boolean(true);
        st.items[1].replace(.undef);
        st.items[2].replace(.undef);
        return true;
    }
    fn dispatchWriteReq(col: *Collection, req: NodeStreamObj.WriteReq) void {
        const s = col.node_stream.?;
        const is_xform = s.role == .transform and s.transform_hook == .callable;
        const hook: ?Callable = if (is_xform) s.transform_hook.callable else if ((s.role == .writable or s.role == .duplex) and s.write_hook == .callable) s.write_hook.callable else null;
        if (hook) |h| {
            s.pending_writes += 1;
            const st = Collection.make(true, &.{ boolean(false), col.read(), req.cb orelse .undef, boolean(is_xform), boolean(false) });
            defer st.drop();
            const next_fn = Callable.make(hookCallbackFn, 2, 0, &.{st.read()});
            NodeStream.callHook(h, col, &.{ req.chunk, str(NodeStream.encName(req.enc)), next_fn }).drop();
            if (pending != null and cancelHookState(st.collection) and s.pending_writes > 0) s.pending_writes -= 1;
            return;
        }
        defer req.chunk.drop();
        defer if (req.cb) |cb| cb.drop();
        if (s.role == .passthrough or s.role == .transform) {
            _ = NodeStream.pushInternal(col, req.chunk, .undef);
            if (pending != null) return;
        }
        if (req.cb) |cb| StreamRuntime.scheduleCb(cb, null);
    }
    fn dispatchWritev(col: *Collection) void {
        const s = col.node_stream.?;
        var batch = s.write_queue;
        s.write_queue = .empty;
        defer batch.deinit(allocator);
        const items = allocator.alloc(V, batch.items.len) catch @panic("out of memory");
        defer allocator.free(items);
        var cbs: std.ArrayList(V) = .empty;
        defer cbs.deinit(allocator);
        for (batch.items, 0..) |req, idx| {
            items[idx] = Collection.make(false, &.{ str("chunk"), req.chunk, str("encoding"), str(NodeStream.encName(req.enc)) });
            if (req.cb) |cb| cbs.append(allocator, cb) catch @panic("out of memory");
        }
        const entries = Collection.make(true, items);
        const cb_arr = if (cbs.items.len > 0) Collection.make(true, cbs.items) else V.undef;
        s.pending_writes += 1;
        const st = Collection.make(true, &.{ boolean(false), col.read(), cb_arr, boolean(false), boolean(false) });
        defer st.drop();
        const next_fn = Callable.make(hookCallbackFn, 2, 0, &.{st.read()});
        NodeStream.callHook(s.writev_hook.callable, col, &.{ entries, next_fn }).drop();
        if (pending != null and cancelHookState(st.collection) and s.pending_writes > 0) s.pending_writes -= 1;
    }
    fn pumpWriteQueue(col: *Collection) void {
        const s = col.node_stream.?;
        if (s.in_write_pump) return;
        s.in_write_pump = true;
        defer s.in_write_pump = false;
        while (s.pending_writes == 0 and s.write_queue.items.len > 0 and !s.destroyed and pending == null) {
            const can_wv = (s.role == .writable or s.role == .duplex) and s.writev_hook == .callable;
            if (can_wv and (s.write_queue.items.len > 1 or s.write_hook != .callable)) {
                dispatchWritev(col);
            } else {
                dispatchWriteReq(col, s.write_queue.orderedRemove(0));
            }
        }
        if (s.writable_ended and s.corked == 0 and s.cork_queue.items.len == 0 and s.pending_writes == 0 and s.write_queue.items.len == 0 and !s.finalizing and !s.destroyed and pending == null) {
            s.finalizing = true;
            StreamRuntime.scheduleCol(.finalize_writable, col);
        }
    }
    fn flushCork(col: *Collection) void {
        const s = col.node_stream.?;
        if (s.cork_queue.items.len > 0) {
            s.write_queue.appendSlice(allocator, s.cork_queue.items) catch @panic("out of memory");
            s.cork_queue.clearRetainingCapacity();
        }
        pumpWriteQueue(col);
    }
    fn reportWriteErr(col: *Collection, cb: ?V, code: []const u8, msg: []const u8) V {
        const s = col.node_stream.?;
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
        const s = col.node_stream.?;
        if (!s.isWritable()) return Flow.throwError("TypeError", "Stream is not writable");
        if (s.destroyed) return reportWriteErr(col, cb, "ERR_STREAM_DESTROYED", "Cannot call write after a stream was destroyed");
        if (s.writable_ended) return reportWriteErr(col, cb, "ERR_STREAM_WRITE_AFTER_END", "write after end");
        if (chunk == .nil) return RtHelpers.throwCodeError("TypeError", "ERR_STREAM_NULL_VALUES", "May not write null values to stream");
        if (chunk == .undef) return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"chunk\" argument must be of type string or an instance of Buffer or Uint8Array");
        const owned: NodeStream.ChunkBuf = if (s.writable_object_mode)
            .{ .val = chunk.read(), .enc = .utf8 }
        else
            NodeStream.toBufferChunk(chunk, enc_arg) orelse return .undef;
        const req = NodeStreamObj.WriteReq{ .chunk = owned.val, .enc = owned.enc, .cb = if (cb) |f| f.read() else null };
        if (s.corked > 0) {
            s.cork_queue.append(allocator, req) catch @panic("out of memory");
        } else {
            s.write_queue.append(allocator, req) catch @panic("out of memory");
            pumpWriteQueue(col);
        }
        return boolean(pending == null and !s.destroyed and s.writableBufferedLen() < s.writable_hwm);
    }
    fn completeWritableFinish(col: *Collection) void {
        const s = col.node_stream.?;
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
        const s = col.node_stream.?;
        if (s.destroyed or s.finish_emitted) return;
        const is_xform = s.role == .transform or s.role == .passthrough;
        const hook: ?Callable = if (is_xform and s.flush_hook == .callable) s.flush_hook.callable else if (!is_xform and s.final_hook == .callable) s.final_hook.callable else null;
        if (hook) |h| {
            const st = Collection.make(true, &.{ boolean(false), col.read(), .undef, boolean(is_xform), boolean(true) });
            defer st.drop();
            const done_fn = Callable.make(hookCallbackFn, 2, 0, &.{st.read()});
            NodeStream.callHook(h, col, &.{done_fn}).drop();
            if (pending != null) _ = cancelHookState(st.collection);
            _ = NodeStream.catchToDestroy(col);
            return;
        }
        completeWritableFinish(col);
    }
    fn endOp(col: *Collection, args: []const V) V {
        const s = col.node_stream.?;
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
        if (w.chunk != .undef and w.chunk != .nil) {
            _ = writeChunk(col, w.chunk, w.enc, null);
            if (pending != null) return .undef;
        }
        s.writable_ended = true;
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
            const s = base.collection.node_stream.?;
            const arg0 = Builtins.arg(args, 0);
            s.encoding = if (arg0 == .nil) null else (BufferBuiltin.parseEncoding(arg0) orelse return RtHelpers.throwCodeError("TypeError", "ERR_UNKNOWN_ENCODING", "Unknown encoding"));
            return base.read();
        }
        if (comptime eq(u8, name, "push")) return NodeStream.pushInternal(base.collection, Builtins.arg(args, 0), Builtins.arg(args, 1));
        if (comptime eq(u8, name, "read")) return NodeStream.readOp(base.collection, args);
        if (comptime eq(u8, name, "pause") or eq(u8, name, "resume")) {
            const resuming = comptime eq(u8, name, "resume");
            const s = base.collection.node_stream.?;
            s.paused = !resuming;
            s.flowing = resuming;
            if (resuming) NodeStream.scheduleDrain(base.collection);
            return base.read();
        }
        if (comptime eq(u8, name, "pipe")) return NodeStream.pipeOp(base, args);
        if (comptime eq(u8, name, "unpipe")) return NodeStream.unpipeOp(base, args);
        if (comptime eq(u8, name, "write")) {
            const w = RtHelpers.parseWriteArgs(args, false);
            return writeChunk(base.collection, w.chunk, w.enc, w.cb);
        }
        if (comptime eq(u8, name, "cork")) {
            const s = base.collection.node_stream.?;
            if (!s.isWritable()) return Flow.throwError("TypeError", "Stream is not writable");
            s.corked += 1;
            return .undef;
        }
        if (comptime eq(u8, name, "uncork")) {
            const s = base.collection.node_stream.?;
            if (!s.isWritable()) return Flow.throwError("TypeError", "Stream is not writable");
            if (s.corked > 0) {
                s.corked -= 1;
                if (s.corked == 0) flushCork(base.collection);
            }
            return .undef;
        }
        if (comptime eq(u8, name, "end")) return endOp(base.collection, args);
        if (comptime eq(u8, name, "destroy")) {
            NodeStream.destroyInternal(base.collection, Builtins.arg(args, 0));
            return base.read();
        }
        fail("unsupported stream method");
    }
};

const StreamPipeline = struct {
    fn prematureOrErr(s: *const NodeStreamObj) V {
        return if (s.errored != .undef) s.errored.read() else NodeStream.makeCodeError("Error", "ERR_STREAM_PREMATURE_CLOSE", "Premature close");
    }
    fn addOnce(s: *NodeStreamObj, ev: []const u8, code: *const fn (Frame) V, arity: usize, env: []const V) void {
        const f = Callable.make(code, arity, 0, env);
        defer f.drop();
        s.addListener(ev, f, true);
    }
    fn settleCommon(st: *Collection, err_opt: ?V, destroy_all: bool) void {
        if (st.items[0].boolean) {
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
        const is_promise = st.items[2].boolean;
        if (err_opt) |err| {
            if (destroy_all and payload == .collection and payload.collection.kind == .array) {
                for (payload.collection.items) |sv| NodeStream.destroyInternal(sv.collection, .undef);
            }
            if (is_promise) PromiseBuiltin.rejectPromise(target.collection, err) else target.callable.call(&.{err}).drop();
            return;
        }
        if (is_promise) PromiseBuiltin.resolvePromise(target.collection, .undef) else target.callable.call(&.{.nil}).drop();
    }
    fn sharedErrFn(frame: Frame) V {
        defer frame.releaseExtra(1);
        const ev = Builtins.arg(frame.args, 0);
        settleCommon(frame.env[0].collection, if (ev == .undef or ev == .nil) Flow.makeNamedError("Error", str("Stream error")) else ev, frame.env[1].boolean);
        return .undef;
    }
    fn pipeDoneFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        settleCommon(frame.env[0].collection, null, true);
        return .undef;
    }
    fn pipeCloseFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const st = frame.env[0].collection;
        if (st.items[0].boolean) return .undef;
        const idx: usize = @intFromFloat(frame.env[1].num);
        const s = st.items[3].collection.items[idx].collection.node_stream.?;
        if (frame.env[2].boolean) {
            settleCommon(st, if (if (s.isWritable()) s.writable_finished else s.readable_ended) null else prematureOrErr(s), true);
            return .undef;
        }
        if (s.destroyed and !(s.readable_ended and (!s.isWritable() or s.writable_finished))) settleCommon(st, prematureOrErr(s), true);
        return .undef;
    }
    fn rejectOrThrow(is_promise: bool, code: []const u8, msg: []const u8) V {
        if (is_promise) {
            const p = Collection.makePromise();
            PromiseBuiltin.rejectPromise(p.collection, NodeStream.makeCodeError("TypeError", code, msg));
            return p;
        }
        return RtHelpers.throwCodeError("TypeError", code, msg);
    }
    fn settleImmediate(is_promise: bool, cb_opt: ?V, err_opt: ?V, ret_val: V) V {
        if (is_promise) {
            ret_val.drop();
            const p = Collection.makePromise();
            if (err_opt) |err| PromiseBuiltin.rejectPromise(p.collection, err) else PromiseBuiltin.resolvePromise(p.collection, .undef);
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
            if (args.len < 2 or args[args.len - 1] != .callable) return rejectOrThrow(false, "ERR_INVALID_ARG_TYPE", "The \"callback\" argument must be of type function");
            cb_opt = args[args.len - 1];
            list = args[0 .. args.len - 1];
        }
        if (list.len == 1 and list[0] == .collection and list[0].collection.kind == .array) list = list[0].collection.items;
        if (list.len < 2) return rejectOrThrow(is_promise, "ERR_MISSING_ARGS", "Pipeline requires at least 2 streams");
        for (list, 0..) |sv, idx| {
            if (sv != .collection or sv.collection.kind != .node_stream) return rejectOrThrow(is_promise, "ERR_INVALID_ARG_TYPE", "Pipeline arguments must be streams");
            const ns = sv.collection.node_stream.?;
            if (idx + 1 < list.len and !ns.isReadable()) return rejectOrThrow(is_promise, "ERR_INVALID_ARG_TYPE", "Pipeline source stream must be readable");
            if (idx > 0 and !ns.isWritable()) return rejectOrThrow(is_promise, "ERR_INVALID_ARG_TYPE", "Pipeline destination stream must be writable");
        }
        for (list) |sv| {
            const ns = sv.collection.node_stream.?;
            if (ns.errored != .undef or ns.destroyed) {
                const err = prematureOrErr(ns);
                for (list) |ov| NodeStream.destroyInternal(ov.collection, .undef);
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
            const ns = sv.collection.node_stream.?;
            addOnce(ns, "error", sharedErrFn, 1, &.{ st.read(), boolean(true) });
            addOnce(ns, "close", pipeCloseFn, 0, &.{ st.read(), Builtins.size(idx), boolean(is_last) });
            if (is_last and (!ns.emit_close or (ns.isWritable() and ns.isReadable()))) {
                addOnce(ns, if (ns.isWritable()) "finish" else "end", pipeDoneFn, 0, &.{st.read()});
            }
        }
        var i: usize = 0;
        while (i + 1 < list.len) : (i += 1) NodeStreamOps.pipeInternal(list[i].collection, list[i + 1].collection, true);
        if (is_promise) return target;
        target.drop();
        return list[list.len - 1].read();
    }
    fn finSideDoneFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const st = frame.env[0].collection;
        if (st.items[0].boolean) return .undef;
        const s = st.items[3].collection.node_stream.?;
        const check_r = st.items[4].boolean;
        const check_w = st.items[5].boolean;
        if ((check_r and !s.readable_ended) or (check_w and !s.writable_finished)) return .undef;
        const wait_close = s.emit_close and (!s.isReadable() or !s.isWritable() or (check_r and check_w));
        if (!wait_close or s.closed) settleCommon(st, null, false);
        return .undef;
    }
    fn finCloseFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const st = frame.env[0].collection;
        if (st.items[0].boolean) return .undef;
        const s = st.items[3].collection.node_stream.?;
        const ok = (!st.items[4].boolean or s.readable_ended) and (!st.items[5].boolean or s.writable_finished);
        const err_opt: ?V = if (st.items[6].boolean and s.errored != .undef) s.errored.read() else if (ok) null else NodeStream.makeCodeError("Error", "ERR_STREAM_PREMATURE_CLOSE", "Premature close");
        settleCommon(st, err_opt, false);
        return .undef;
    }
    fn finCleanupFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        if (frame.env.len == 0 or frame.env[0].collection.items[0].boolean) return .undef;
        const st = frame.env[0].collection;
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
        if (!is_promise and (cb_opt == null or cb_opt.? != .callable)) return rejectOrThrow(false, "ERR_INVALID_ARG_TYPE", "The \"callback\" argument must be of type function");
        if (sv != .collection or sv.collection.kind != .node_stream) return rejectOrThrow(is_promise, "ERR_INVALID_ARG_TYPE", "The \"stream\" argument must be a stream");
        const s = sv.collection.node_stream.?;
        const check_r = NodeStream.optBool(opt_v, "readable", s.isReadable());
        const check_w = NodeStream.optBool(opt_v, "writable", s.isWritable());
        const check_err = NodeStream.optBool(opt_v, "error", true);
        const noop = if (is_promise) V.undef else Callable.make(finCleanupFn, 0, 0, &.{});
        if (check_err and s.errored != .undef) return settleImmediate(is_promise, cb_opt, s.errored.read(), noop);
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
