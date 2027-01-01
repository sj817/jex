// Native node:stream async runtime, readable/writable/transform ops, pipeline, and finished.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const BufferBuiltin = _zls.BufferBuiltin;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const NodeStream = _zls.NodeStream;
const NodeStreamIo = _zls.NodeStreamIo;
const NodeStreamObj = _zls.NodeStreamObj;
const RtHelpers = _zls.RtHelpers;
const StreamBp = _zls.StreamBp;
const StreamRuntime = _zls.StreamRuntime;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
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
            const should_end = b43: {
                if (idx < saved_flags.items.len) break :b43 saved_flags.items[idx];
                break :b43 true;
            };
            if (should_end and pending == null) NodeStreamIo.pipeEndDest(dest);
        }
        if (pending == null and (!s.isWritable() or s.finish_emitted)) {
            NodeStream.scheduleClose(col);
        }
    }

    fn drainReadable(col: *Collection) void {
        const s = col.data.node_stream.?;
        while (s.flowing and !s.paused and !s.pipe_paused and !s.destroyed and pending == null) {
            if (s.read_queue.items.len == 0 and !s.push_eof and s.read_hook.isCall() and !s.in_read) {
                s.in_read = true;
                NodeStream.callHook(s.read_hook.asCall(), col, &.{Builtins.size(s.readable_hwm)}).drop();
                s.in_read = false;
                if (NodeStream.catchToDestroy(col) or
                    s.destroyed or
                    !s.flowing or
                    s.paused or
                    s.pipe_paused)
                {
                    return;
                }
            }
            if (s.read_queue.items.len > 0) {
                const chunk = NodeStream.formatOutChunk(s, s.read_queue.orderedRemove(0));
                defer chunk.drop();
                const dest_snap = allocator.alloc(*Collection, s.pipe_dests.items.len) catch
                    @panic("out of memory");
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

    fn runWriteHook(
        col: *Collection,
        hook: Callable,
        call_args: []const V,
        cb_val: V,
        is_xform: bool,
        sz: usize,
    ) void {
        const s = col.data.node_stream.?;
        s.pending_writes += 1;
        s.in_flight_size += sz;
        const id = StreamBp.registerHook(col, cb_val, is_xform, false, sz);
        var full: [3]V = undefined;
        for (call_args, 0..) |a, i| full[i] = a;
        full[call_args.len] = Callable.make(hookCallbackFn, 2, 0, &.{num(@floatFromInt(id))});
        NodeStream.callHook(hook, col, full[0 .. call_args.len + 1]).drop();
        if (pending != null) {
            if (StreamBp.takeHook(id)) |sl| {
                sl.deinit();
                s.pending_writes -|= 1;
                s.in_flight_size -|= sz;
            }
        }
    }

    fn dispatchWriteReq(col: *Collection, req: NodeStreamObj.WriteReq) void {
        const s = col.data.node_stream.?;
        const is_xform = s.role == .transform and s.transform_hook.isCall();
        const hook: ?Callable = blk: {
            if (is_xform) {
                break :blk s.transform_hook.asCall();
            } else if ((s.role == .writable or s.role == .duplex) and s.write_hook.isCall()) {
                break :blk s.write_hook.asCall();
            } else {
                break :blk null;
            }
        };
        if (hook) |h| {
            return runWriteHook(
                col,
                h,
                &.{ req.chunk, str(NodeStream.encName(req.enc)) },
                req.cb orelse .undef,
                is_xform,
                req.size,
            );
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
            items[idx] =
                Collection.make(
                    false,
                    &.{ str("chunk"), req.chunk, str("encoding"), str(NodeStream.encName(req.enc)) },
                );
            if (req.cb) |cb| cbs.append(allocator, cb) catch @panic("out of memory");
        }
        const cb_arr = b197: {
            if (cbs.items.len > 0) break :b197 Collection.make(true, cbs.items);
            break :b197 V.undef;
        };
        runWriteHook(
            col,
            s.writev_hook.asCall(),
            &.{Collection.make(true, items)},
            cb_arr,
            false,
            batch_size,
        );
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
            if (s.hasListener("error")) {
                StreamRuntime.schedule(.{ .kind = .emit_error, .target = col.read(), .arg = err.read() });
            }

            return boolean(false);
        }

        return RtHelpers.throwCodeError("Error", code, msg);
    }

    fn writeChunk(col: *Collection, chunk: V, enc_arg: V, cb: ?V) V {
        const s = col.data.node_stream.?;
        if (!s.isWritable()) return Flow.throwError("TypeError", "Stream is not writable");
        if (s.destroyed) {
            return reportWriteErr(
                col,
                cb,
                "ERR_STREAM_DESTROYED",
                "Cannot call write after a stream was destroyed",
            );
        }
        if (s.writable_ended) {
            return reportWriteErr(col, cb, "ERR_STREAM_WRITE_AFTER_END", "write after end");
        }
        if (chunk.isNil()) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_STREAM_NULL_VALUES",
                "May not write null values to stream",
            );
        }
        if (chunk.isUndef()) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"chunk\" argument must be of type string or an instance of Buffer or Uint8Array",
            );
        }
        const owned: NodeStream.ChunkBuf = if (s.writable_object_mode)
            .{ .val = chunk.read(), .enc = .utf8 }
        else
            NodeStream.toBufferChunk(chunk, enc_arg) orelse return .undef;
        const req =
            NodeStreamObj.WriteReq{ .chunk = owned.val, .enc = owned.enc, .cb = cb_blk: {
                if (cb) |f| break :cb_blk f.read();
                break :cb_blk null;
            }, .size = StreamBp.chunkSize(
                s.writable_object_mode,
                owned.val,
            ) };
        if (s.corked > 0) {
            s.cork_queue.append(allocator, req) catch @panic("out of memory");
        } else {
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
        if ((s.role == .transform or s.role == .passthrough) and s.flowing and !s.paused and !s.end_emitted) {
            NodeStream.scheduleDrain(col);
        }
        if (!s.isReadable() or s.end_emitted) NodeStream.scheduleClose(col);
    }

    fn finalizeWritable(col: *Collection) void {
        const s = col.data.node_stream.?;
        if (s.destroyed or s.finish_emitted) return;
        const is_xform = s.role == .transform or s.role == .passthrough;
        const hook: ?Callable = blk: {
            if (is_xform and s.flush_hook.isCall()) {
                break :blk s.flush_hook.asCall();
            } else if (!is_xform and s.final_hook.isCall()) {
                break :blk s.final_hook.asCall();
            } else {
                break :blk null;
            }
        };
        if (hook) |h| {
            const id = StreamBp.registerHook(col, .undef, is_xform, true, 0);
            NodeStream.callHook(
                h,
                col,
                &.{Callable.make(hookCallbackFn, 2, 0, &.{num(@floatFromInt(id))})},
            ).drop();
            if (pending != null) {
                if (StreamBp.takeHook(id)) |sl| sl.deinit();
            }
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
            if (w.cb) |cb| {
                StreamRuntime.scheduleCb(
                    cb,
                    NodeStream.makeCodeError(
                        "Error",
                        "ERR_STREAM_DESTROYED",
                        "Cannot call end after a stream was destroyed",
                    ),
                );
            }

            return col.read();
        }
        if (s.writable_ended) {
            if (w.cb) |cb| {
                if (s.finish_emitted) {
                    StreamRuntime.scheduleCb(cb, null);
                } else {
                    s.addListener("finish", cb, true);
                }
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
        if (comptime eq(u8, name, "on") or eq(u8, name, "addListener") or eq(u8, name, "once") or eq(
            u8,
            name,
            "prependListener",
        ) or eq(
            u8,
            name,
            "prependOnceListener",
        ) or eq(u8, name, "off") or eq(u8, name, "removeListener") or eq(
            u8,
            name,
            "removeAllListeners",
        ) or eq(u8, name, "listenerCount") or eq(u8, name, "listeners") or
            eq(u8, name, "rawListeners") or eq(u8, name, "eventNames") or eq(u8, name, "emit"))
        {
            return NodeStream.listenerOp(name, base, args);
        }
        if (comptime eq(u8, name, "setEncoding")) {
            const s = base.asCol().data.node_stream.?;
            const arg0 = Builtins.arg(args, 0);
            s.encoding =
                if (arg0.isNil()) null else (BufferBuiltin.parseEncoding(arg0) orelse
                    return RtHelpers.throwCodeError(
                        "TypeError",
                        "ERR_UNKNOWN_ENCODING",
                        "Unknown encoding",
                    ));
            return base.read();
        }
        if (comptime eq(u8, name, "push")) {
            return NodeStream.pushInternal(base.asCol(), Builtins.arg(args, 0), Builtins.arg(args, 1));
        }
        if (comptime eq(u8, name, "read")) return NodeStream.readOp(base.asCol(), args);
        if (comptime eq(u8, name, "isPaused")) {
            return boolean(base.asCol().data.node_stream.?.paused);
        }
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
