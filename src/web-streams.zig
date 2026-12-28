// Native WHATWG Web Streams core types, constructors, lifecycle, readable state machine, and property/method dispatch.
const TeeState = struct {
    reader_col: ?*Collection = null,
    branch_col: [2]?*Collection = .{ null, null },
    canceled: [2]bool = .{ false, false },
    reasons: [2]V = .{ .undef, .undef },
    reading: bool = false,
    cancel_p: ?*Collection = null,
    refs: usize = 2,

    fn clearRefs(self: *TeeState) void {
        const rc = self.reader_col;
        const cp = self.cancel_p;
        const r0 = self.reasons[0];
        const r1 = self.reasons[1];
        self.reader_col = null;
        self.cancel_p = null;
        self.reasons = .{ .undef, .undef };
        if (rc) |c| c.drop();
        if (cp) |c| c.drop();
        r0.drop();
        r1.drop();
    }
    fn release(self: *TeeState) void {
        self.refs -= 1;
        if (self.refs != 0) return;
        self.clearRefs();
        allocator.destroy(self);
    }
    fn reaches(self: *const TeeState, target: *Collection) bool {
        if (self.reader_col) |c| if (c.reaches(target)) return true;
        for (self.reasons) |v| if (v.storage()) |n| if (n.reaches(target)) return true;
        return false;
    }
};

const WebStreamObj = struct {
    const Kind = enum { readable, writable, transform, compression, decompression, reader, writer, r_ctrl, w_ctrl, t_ctrl };
    const State = enum { readable, closed, errored };
    const WriteReq = struct { chunk: V, promise: *Collection, is_close: bool };

    kind: Kind,
    r_state: State = .readable,
    r_queue: std.ArrayList(V) = .empty,
    r_read_reqs: std.ArrayList(*Collection) = .empty,
    r_closed_p: ?*Collection = null,
    r_error: V = .undef,
    r_locked: bool = false,
    r_pull_fn: V = .undef,
    r_cancel_fn: V = .undef,
    r_pulling: bool = false,
    r_pull_again: bool = false,
    r_started: bool = false,
    r_close_requested: bool = false,
    tee: ?*TeeState = null,
    tee_idx: u1 = 0,
    w_state: State = .readable,
    w_closing: bool = false,
    w_error: V = .undef,
    w_locked: bool = false,
    w_closed_p: ?*Collection = null,
    w_write_fn: V = .undef,
    w_close_fn: V = .undef,
    w_abort_fn: V = .undef,
    w_started: bool = false,
    w_in_flight: bool = false,
    w_queue: std.ArrayList(WriteReq) = .empty,
    t_readable: ?*Collection = null,
    t_writable: ?*Collection = null,
    owner: ?*Collection = null,

    fn create(kind: Kind) *WebStreamObj {
        const ws = allocator.create(WebStreamObj) catch @panic("out of memory");
        ws.* = .{ .kind = kind };
        WebStreamRuntime.all_ws.append(allocator, ws) catch @panic("out of memory");
        return ws;
    }
    fn clearCallbacks(self: *WebStreamObj) void {
        var saved_rq = self.r_queue;
        var saved_reqs = self.r_read_reqs;
        var saved_wq = self.w_queue;
        self.r_queue = .empty;
        self.r_read_reqs = .empty;
        self.w_queue = .empty;
        const singles = [_]V{ self.r_error, self.r_pull_fn, self.r_cancel_fn, self.w_error, self.w_write_fn, self.w_close_fn, self.w_abort_fn };
        inline for (.{ &self.r_error, &self.r_pull_fn, &self.r_cancel_fn, &self.w_error, &self.w_write_fn, &self.w_close_fn, &self.w_abort_fn }) |slot| slot.* = .undef;
        const cols = [_]?*Collection{ self.r_closed_p, self.w_closed_p, self.t_readable, self.t_writable, self.owner };
        inline for (.{ &self.r_closed_p, &self.w_closed_p, &self.t_readable, &self.t_writable, &self.owner }) |slot| slot.* = null;
        const saved_tee = self.tee;
        const idx = self.tee_idx;
        self.tee = null;
        if (saved_tee) |t| {
            t.branch_col[idx] = null;
            if (t.branch_col[0] == null and t.branch_col[1] == null) t.clearRefs();
            t.release();
        }
        NodeHttpClient.dropList(&saved_rq);
        for (saved_reqs.items) |p| p.drop();
        saved_reqs.deinit(allocator);
        for (saved_wq.items) |req| {
            req.chunk.drop();
            req.promise.drop();
        }
        saved_wq.deinit(allocator);
        for (singles) |v| v.drop();
        for (cols) |c_opt| if (c_opt) |c| c.drop();
    }
    fn deinit(self: *WebStreamObj) void {
        if (std.mem.indexOfScalar(*WebStreamObj, WebStreamRuntime.all_ws.items, self)) |idx| _ = WebStreamRuntime.all_ws.swapRemove(idx);
        self.clearCallbacks();
        allocator.destroy(self);
    }
    fn reaches(self: *const WebStreamObj, target: *Collection) bool {
        const singles = [_]V{ self.r_error, self.r_pull_fn, self.r_cancel_fn, self.w_error, self.w_write_fn, self.w_close_fn, self.w_abort_fn };
        for (singles) |v| if (v.storage()) |n| if (n.reaches(target)) return true;
        const cols = [_]?*Collection{ self.t_readable, self.t_writable, self.owner };
        for (cols) |c_opt| if (c_opt) |c| if (c.reaches(target)) return true;
        for (self.r_queue.items) |v| if (v.storage()) |n| if (n.reaches(target)) return true;
        for (self.w_queue.items) |req| {
            if (req.chunk.storage()) |n| if (n.reaches(target)) return true;
        }
        return if (self.tee) |t| t.reaches(target) else false;
    }
};

const WebStreamRuntime = struct {
    var all_ws: std.ArrayList(*WebStreamObj) = .empty;
    fn hasActive() bool {
        return false;
    }
    fn poll() bool {
        return false;
    }
    fn cleanup() void {
        while (all_ws.items.len > 0) all_ws.pop().?.clearCallbacks();
        all_ws.deinit(allocator);
        all_ws = .empty;
    }
};

const WebStreams = struct {
    const eq = std.mem.eql;
    const StartRes = enum { sync_ok, async_pending, threw };

    fn makeReadResult(val: V, done: bool) V {
        return Collection.make(false, &.{ str("value"), val, str("done"), boolean(done) });
    }
    fn resolvedUndef() V {
        const p = Collection.makePromise();
        PromiseBuiltin.resolvePromise(p.collection, .undef);
        return p;
    }
    fn rejectedPromise(reason: V) V {
        const p = Collection.makePromise();
        PromiseBuiltin.rejectPromise(p.collection, reason);
        return p;
    }
    fn rejectType(msg: []const u8) V {
        return rejectedPromise(Flow.makeNamedError("TypeError", str(msg)));
    }
    fn rejectHandled(p: *Collection, reason: V) void {
        PromiseBuiltin.rejectPromise(p, reason);
        Microtasks.markHandled(p);
    }
    fn settleClosedSlot(slot: *?*Collection, err_opt: ?V) void {
        const cp = slot.* orelse return;
        slot.* = null;
        if (err_opt) |e| rejectHandled(cp, e.read()) else PromiseBuiltin.resolvePromise(cp, .undef);
        cp.drop();
    }
    fn settleReadReqs(list: *std.ArrayList(*Collection), err_opt: ?V) void {
        var reqs = list.*;
        list.* = .empty;
        for (reqs.items) |p| {
            if (err_opt) |e| PromiseBuiltin.rejectPromise(p, e.read()) else PromiseBuiltin.resolvePromise(p, makeReadResult(.undef, true));
            p.drop();
        }
        reqs.deinit(allocator);
    }
    fn dupEnv(borrowed: []const V, buf: *[4]V) []const V {
        for (borrowed, 0..) |v, i| buf[i] = v.read();
        return buf[0..borrowed.len];
    }
    fn attach2(p_col: *Collection, f_ok: *const fn (Frame) V, f_err: *const fn (Frame) V, borrowed_env: []const V) void {
        var b1: [4]V = undefined;
        var b2: [4]V = undefined;
        PromiseBuiltin.attachReaction(p_col, .{
            .on_fulfilled = Callable.make(f_ok, 1, 0, dupEnv(borrowed_env, &b1)),
            .on_rejected = Callable.make(f_err, 1, 0, dupEnv(borrowed_env, &b2)),
        });
    }
    fn resolveUndefFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        return .undef;
    }
    fn wrapVoidPromise(res: V) V {
        if (res != .collection or res.collection.kind != .promise) {
            res.drop();
            return resolvedUndef();
        }
        defer res.drop();
        const on_f = Callable.make(resolveUndefFn, 1, 0, &.{});
        defer on_f.drop();
        return PromiseBuiltin.thenMethod(res, &.{on_f});
    }
    fn makeController(kind: WebStreamObj.Kind, owner_col: *Collection) V {
        const ctrl = WebStreamObj.create(kind);
        ctrl.owner = owner_col.read().collection;
        return Collection.makeWebStream(ctrl);
    }
    fn extractHooks(src: V, comptime keys: []const []const u8, err_msg: []const u8) ?[keys.len]V {
        var out: [keys.len]V = @splat(.undef);
        if (src == .undef or src == .nil) return out;
        if (src != .collection or src.collection.kind != .object) {
            _ = Flow.throwError("TypeError", err_msg);
            return null;
        }
        inline for (keys, 0..) |k, i| {
            if (src.collection.lookup(k)) |slot| if (slot.* != .undef) {
                if (slot.* != .callable) {
                    _ = Flow.throwError("TypeError", "Stream callback must be a function");
                    return null;
                }
                out[i] = slot.*;
            };
        }
        return out;
    }
    fn startOkFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        for (frame.env) |ev| {
            const col = ev.collection;
            const ws = col.web_stream.?;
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
            const ws = ev.collection.web_stream.?;
            if (ws.kind == .readable) errorReadable(ws, reason) else WebStreamOps.errorWritable(ws, reason);
        }
        return .undef;
    }
    fn runStartHook(start_fn: V, ctrl_kind: WebStreamObj.Kind, owner: *Collection, env: []const V) StartRes {
        if (start_fn != .callable) return .sync_ok;
        const res = start_fn.callable.call(&.{makeController(ctrl_kind, owner)});
        if (pending != null) {
            res.drop();
            return .threw;
        }
        if (res == .collection and res.collection.kind == .promise) {
            attach2(res.collection, startOkFn, startErrFn, env);
            res.drop();
            return .async_pending;
        }
        res.drop();
        return .sync_ok;
    }
    fn readableNew(args: []const V) V {
        if (!use_arc) fail("Web Streams require ARC");
        defer Builtins.release(args);
        const hooks = extractHooks(Builtins.arg(args, 0), &.{ "start", "pull", "cancel" }, "Underlying source must be an object") orelse return .undef;
        const rs = WebStreamObj.create(.readable);
        if (hooks[1] == .callable) rs.r_pull_fn = hooks[1].read();
        if (hooks[2] == .callable) rs.r_cancel_fn = hooks[2].read();
        const rs_v = Collection.makeWebStream(rs);
        switch (runStartHook(hooks[0], .r_ctrl, rs_v.collection, &.{rs_v})) {
            .threw => {
                rs_v.drop();
                return .undef;
            },
            .async_pending => return rs_v,
            .sync_ok => {},
        }
        if (rs.r_pull_fn == .callable and rs.r_state == .readable and !rs.r_close_requested and rs.r_queue.items.len == 0) {
            Microtasks.enqueue(.{ .callback = Callable.make(startOkFn, 0, 0, &.{rs_v.read()}) });
        } else rs.r_started = true;
        return rs_v;
    }
    fn writableNew(args: []const V) V {
        if (!use_arc) fail("Web Streams require ARC");
        defer Builtins.release(args);
        const hooks = extractHooks(Builtins.arg(args, 0), &.{ "start", "write", "close", "abort" }, "Underlying sink must be an object") orelse return .undef;
        const ws = WebStreamObj.create(.writable);
        if (hooks[1] == .callable) ws.w_write_fn = hooks[1].read();
        if (hooks[2] == .callable) ws.w_close_fn = hooks[2].read();
        if (hooks[3] == .callable) ws.w_abort_fn = hooks[3].read();
        const ws_v = Collection.makeWebStream(ws);
        switch (runStartHook(hooks[0], .w_ctrl, ws_v.collection, &.{ws_v})) {
            .threw => {
                ws_v.drop();
                return .undef;
            },
            .async_pending => return ws_v,
            .sync_ok => ws.w_started = true,
        }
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
        WebStreamOps.attachTransformHooks(ws, rs_v.collection, hooks[1], hooks[2]);
        const ts = WebStreamObj.create(.transform);
        ts.t_readable = rs_v.collection;
        ts.t_writable = ws_v.collection;
        const ts_v = Collection.makeWebStream(ts);
        switch (runStartHook(hooks[0], .t_ctrl, rs_v.collection, &.{ rs_v, ws_v })) {
            .threw => {
                ts_v.drop();
                return .undef;
            },
            .async_pending => return ts_v,
            .sync_ok => {
                rs.r_started = true;
                ws.w_started = true;
            },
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
    fn finishCloseReadable(rs: *WebStreamObj) void {
        if (rs.r_state != .readable) return;
        rs.r_state = .closed;
        rs.r_close_requested = true;
        settleReadReqs(&rs.r_read_reqs, null);
        settleClosedSlot(&rs.r_closed_p, null);
        rs.r_pull_fn.replace(.undef);
        rs.r_cancel_fn.replace(.undef);
    }
    fn requestCloseReadable(rs: *WebStreamObj) void {
        if (rs.r_state != .readable or rs.r_close_requested) return;
        rs.r_close_requested = true;
        if (rs.r_queue.items.len == 0) finishCloseReadable(rs);
    }
    fn errorReadable(rs: *WebStreamObj, reason: V) void {
        if (rs.r_state != .readable) return;
        rs.r_state = .errored;
        rs.r_error.replace(reason.read());
        var saved_q = rs.r_queue;
        rs.r_queue = .empty;
        NodeHttpClient.dropList(&saved_q);
        settleReadReqs(&rs.r_read_reqs, reason);
        settleClosedSlot(&rs.r_closed_p, reason);
        rs.r_pull_fn.replace(.undef);
        rs.r_cancel_fn.replace(.undef);
    }
    fn enqueueChunk(rs: *WebStreamObj, chunk: V) void {
        if (rs.r_read_reqs.items.len > 0) {
            const p = rs.r_read_reqs.orderedRemove(0);
            defer p.drop();
            PromiseBuiltin.resolvePromise(p, makeReadResult(chunk, false));
        } else rs.r_queue.append(allocator, chunk) catch @panic("out of memory");
    }
    fn pullDoneOk(frame: Frame) V {
        defer Builtins.release(frame.args);
        const rs_col = frame.env[0].collection;
        const rs = rs_col.web_stream.?;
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
        const rs = frame.env[0].collection.web_stream.?;
        rs.r_pulling = false;
        errorReadable(rs, reason);
        return .undef;
    }
    fn callPullIfNeeded(rs_col: *Collection) void {
        const rs = rs_col.web_stream.?;
        if (rs.tee) |t| return WebStreamOps.teePull(t);
        if (!rs.r_started or rs.r_state != .readable or rs.r_close_requested or rs.r_pull_fn != .callable) return;
        if (rs.r_read_reqs.items.len == 0 and rs.r_queue.items.len > 0) return;
        if (rs.r_pulling) {
            rs.r_pull_again = true;
            return;
        }
        rs.r_pulling = true;
        const pull_fn = rs.r_pull_fn.read();
        defer pull_fn.drop();
        const res = pull_fn.callable.call(&.{makeController(.r_ctrl, rs_col)});
        if (pending != null) {
            res.drop();
            const err = Flow.caught();
            defer err.drop();
            rs.r_pulling = false;
            errorReadable(rs, err);
            return;
        }
        if (res == .collection and res.collection.kind == .promise) {
            attach2(res.collection, pullDoneOk, pullDoneErr, &.{.{ .collection = rs_col }});
            res.drop();
            return;
        }
        res.drop();
        rs.r_pulling = false;
        if (rs.r_pull_again) {
            rs.r_pull_again = false;
            callPullIfNeeded(rs_col);
        }
    }
    fn desiredSize(state: WebStreamObj.State, closing: bool, q_len: usize) V {
        if (state == .errored) return V.nil;
        if (state == .closed or closing) return num(0);
        return num(1.0 - @as(f64, @floatFromInt(q_len)));
    }
    fn writerReadyPromise(writer: *const WebStreamObj) V {
        const owner = writer.owner orelse return rejectType("Writer lock was released");
        const ws = owner.web_stream.?;
        if (ws.w_state == .errored) return rejectedPromise(ws.w_error.read());
        return if (ws.w_state == .closed or ws.w_closing) rejectType("WritableStream is closed") else resolvedUndef();
    }
    fn guardMembers(name: []const u8, members: []const []const u8, msg: []const u8) V {
        for (members) |m| if (eq(u8, name, m)) fail(msg);
        return .undef;
    }
    fn getProperty(ws: *const WebStreamObj, name: []const u8) V {
        return switch (ws.kind) {
            .readable => if (eq(u8, name, "locked")) boolean(ws.r_locked) else guardMembers(name, &.{ "getReader", "cancel", "pipeTo", "pipeThrough", "tee" }, "ReadableStream methods require direct calls"),
            .writable => if (eq(u8, name, "locked")) boolean(ws.w_locked) else guardMembers(name, &.{ "getWriter", "abort", "close" }, "WritableStream methods require direct calls"),
            .transform, .compression, .decompression => if (eq(u8, name, "readable")) ws.t_readable.?.read() else if (eq(u8, name, "writable")) ws.t_writable.?.read() else .undef,
            .reader => if (eq(u8, name, "closed")) ws.r_closed_p.?.read() else guardMembers(name, &.{ "read", "cancel", "releaseLock" }, "ReadableStreamDefaultReader methods require direct calls"),
            .writer => if (eq(u8, name, "closed")) ws.w_closed_p.?.read() else if (eq(u8, name, "ready")) writerReadyPromise(ws) else if (eq(u8, name, "desiredSize")) (if (ws.owner) |o| desiredSize(o.web_stream.?.w_state, o.web_stream.?.w_closing, o.web_stream.?.w_queue.items.len) else Flow.throwError("TypeError", "Writer lock was released")) else guardMembers(name, &.{ "write", "close", "abort", "releaseLock" }, "WritableStreamDefaultWriter methods require direct calls"),
            .r_ctrl => if (eq(u8, name, "desiredSize")) (if (ws.owner) |o| desiredSize(o.web_stream.?.r_state, o.web_stream.?.r_close_requested, o.web_stream.?.r_queue.items.len) else V.nil) else guardMembers(name, &.{ "enqueue", "close", "error" }, "ReadableStreamDefaultController methods require direct calls"),
            .t_ctrl => if (eq(u8, name, "desiredSize")) (if (ws.owner) |o| desiredSize(o.web_stream.?.r_state, o.web_stream.?.r_close_requested, o.web_stream.?.r_queue.items.len) else V.nil) else guardMembers(name, &.{ "enqueue", "error", "terminate" }, "TransformStreamDefaultController methods require direct calls"),
            .w_ctrl => guardMembers(name, &.{"error"}, "WritableStreamDefaultController methods require direct calls"),
        };
    }
    fn method(comptime name: []const u8, base: V, args: []const V) V {
        const col = base.collection;
        const ws = col.web_stream.?;
        if (comptime eq(u8, name, "getReader")) return WebStreamOps.acquireLock(col, false);
        if (comptime eq(u8, name, "getWriter")) return WebStreamOps.acquireLock(col, true);
        if (comptime eq(u8, name, "pipeThrough")) return WebStreamOps.pipeThrough(col, args);
        if (comptime eq(u8, name, "pipeTo")) return WebStreamOps.pipeTo(col, args);
        if (comptime eq(u8, name, "tee")) return WebStreamOps.tee(col);
        if (comptime eq(u8, name, "read")) return WebStreamOps.readerRead(col);
        if (comptime eq(u8, name, "write")) return WebStreamOps.writerWrite(col, Builtins.arg(args, 0));
        if (comptime eq(u8, name, "enqueue")) return WebStreamOps.ctrlEnqueue(ws, Builtins.arg(args, 0));
        if (comptime eq(u8, name, "terminate")) return WebStreamOps.ctrlTerminate(ws);
        if (comptime eq(u8, name, "error")) return WebStreamOps.ctrlError(ws, Builtins.arg(args, 0));
        if (comptime eq(u8, name, "cancel")) return WebStreamOps.cancelDispatch(col, Builtins.arg(args, 0));
        if (comptime eq(u8, name, "close")) return WebStreamOps.closeDispatch(col);
        if (comptime eq(u8, name, "abort")) return WebStreamOps.abortDispatch(col, Builtins.arg(args, 0));
        if (comptime eq(u8, name, "releaseLock")) return WebStreamOps.releaseLock(ws);
        fail("unsupported WebStream method");
    }
};
