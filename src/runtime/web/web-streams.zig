// Native WHATWG Web Streams core types, constructors, lifecycle, readable state machine, and property/method dispatch.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const BufferBuiltin = _zls.BufferBuiltin;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const DataViewObj = _zls.DataViewObj;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const Microtasks = _zls.Microtasks;
const PromiseBuiltin = _zls.PromiseBuiltin;
const RtHelpers = _zls.RtHelpers;
const StreamBp = _zls.StreamBp;
const TypedArrayObj = _zls.TypedArrayObj;
const V = _zls.V;
const WebStreamOps = _zls.WebStreamOps;
const boolean = _zls.boolean;
const fail = _zls.fail;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const TeeState = struct {
    reader_col: ?*Collection = null,
    branch_col: [2]?*Collection = .{ null, null },
    canceled: [2]bool = .{ false, false },
    reasons: [2]V = .{ .undef, .undef },
    reading: bool = false,
    cancel_p: ?*Collection = null,
    refs: usize = 2,

    fn clearRefs(self: *TeeState) void {
        const cols = [_]?*Collection{ self.reader_col, self.cancel_p };
        const rs = self.reasons;
        self.reader_col = null;
        self.cancel_p = null;
        self.reasons = .{ .undef, .undef };
        for (cols) |c_opt| if (c_opt) |c| c.drop();
        for (rs) |r| r.drop();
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

pub const WebStreamObj = struct {
    const Kind = enum { readable, writable, transform, compression, decompression, reader, writer, r_ctrl, w_ctrl, t_ctrl, byob_req };
    const State = enum { readable, closed, errored };
    const WriteReq = struct { chunk: V, promise: *Collection, is_close: bool, size: f64 = 0.0 };
    const ByobReq = struct { view: V, promise: *Collection, is_auto: bool = false };

    kind: Kind,
    r_state: State = .readable,
    r_is_bytes: bool = false,
    is_byob: bool = false,
    byob_responded: bool = false,
    r_auto_alloc: usize = 0,
    r_hwm: f64 = 1.0,
    r_size_fn: V = .undef,
    r_queue_size: f64 = 0.0,
    r_queue_sizes: std.ArrayList(f64) = .empty,
    r_queue: std.ArrayList(V) = .empty,
    r_read_reqs: std.ArrayList(*Collection) = .empty,
    r_byob_reqs: std.ArrayList(ByobReq) = .empty,
    r_closed_p: ?*Collection = null,
    r_error: V = .undef,
    byob_view: V = .undef,
    byob_promise: ?*Collection = null,
    r_locked: bool = false,
    r_pull_fn: V = .undef,
    r_cancel_fn: V = .undef,
    r_pulling: bool = false,
    r_pull_again: bool = false,
    r_started: bool = false,
    r_close_requested: bool = false,
    t_is_transform: bool = false,
    t_backpressure: bool = false,
    t_bp_change_p: ?*Collection = null,
    tee: ?*TeeState = null,
    tee_idx: u1 = 0,
    w_state: State = .readable,
    w_closing: bool = false,
    w_error: V = .undef,
    w_locked: bool = false,
    w_closed_p: ?*Collection = null,
    w_ready_p: ?*Collection = null,
    w_hwm: f64 = 1.0,
    w_size_fn: V = .undef,
    w_queue_size: f64 = 0.0,
    w_in_flight_size: f64 = 0.0,
    w_backpressure: bool = false,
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
    fn dropReqList(list: anytype) void {
        var saved = list.*;
        list.* = .empty;
        for (saved.items) |req| {
            if (@hasField(@TypeOf(req), "view")) req.view.drop() else req.chunk.drop();
            req.promise.drop();
        }
        saved.deinit(allocator);
    }
    fn clearCallbacks(self: *WebStreamObj) void {
        var saved_reqs = self.r_read_reqs;
        self.r_read_reqs = .empty;
        const singles = [_]V{ self.r_error, self.r_pull_fn, self.r_cancel_fn, self.r_size_fn, self.w_error, self.w_write_fn, self.w_close_fn, self.w_abort_fn, self.w_size_fn, self.byob_view };
        inline for (.{ &self.r_error, &self.r_pull_fn, &self.r_cancel_fn, &self.r_size_fn, &self.w_error, &self.w_write_fn, &self.w_close_fn, &self.w_abort_fn, &self.w_size_fn, &self.byob_view }) |slot| slot.* = .undef;
        const cols = [_]?*Collection{ self.r_closed_p, self.w_closed_p, self.w_ready_p, self.t_bp_change_p, self.t_readable, self.t_writable, self.owner, self.byob_promise };
        inline for (.{ &self.r_closed_p, &self.w_closed_p, &self.w_ready_p, &self.t_bp_change_p, &self.t_readable, &self.t_writable, &self.owner, &self.byob_promise }) |slot| slot.* = null;
        const saved_tee = self.tee;
        const idx = self.tee_idx;
        self.tee = null;
        if (saved_tee) |t| {
            t.branch_col[idx] = null;
            if (t.branch_col[0] == null and t.branch_col[1] == null) t.clearRefs();
            t.release();
        }
        RtHelpers.clearVLists(.{&self.r_queue});
        StreamBp.deinitWebBpState(self);
        for (saved_reqs.items) |p| p.drop();
        saved_reqs.deinit(allocator);
        dropReqList(&self.r_byob_reqs);
        dropReqList(&self.w_queue);
        for (singles) |v| v.drop();
        for (cols) |c_opt| if (c_opt) |c| c.drop();
    }
    fn deinit(self: *WebStreamObj) void {
        if (std.mem.indexOfScalar(*WebStreamObj, WebStreamRuntime.all_ws.items, self)) |idx| _ = WebStreamRuntime.all_ws.swapRemove(idx);
        self.clearCallbacks();
        allocator.destroy(self);
    }
    fn reaches(self: *const WebStreamObj, target: *Collection) bool {
        const singles = [_]V{ self.r_error, self.r_pull_fn, self.r_cancel_fn, self.r_size_fn, self.w_error, self.w_write_fn, self.w_close_fn, self.w_abort_fn, self.w_size_fn, self.byob_view };
        if (RtHelpers.reachesLists(.{ singles[0..], self.r_queue.items }, target)) return true;
        for ([_]?*Collection{ self.t_readable, self.t_writable, self.owner, self.byob_promise }) |c_opt| if (c_opt) |c| if (c.reaches(target)) return true;
        for (self.r_byob_reqs.items) |req| if (req.view.storage()) |n| if (n.reaches(target)) return true;
        for (self.w_queue.items) |req| if (req.chunk.storage()) |n| if (n.reaches(target)) return true;
        return if (self.tee) |t| t.reaches(target) else false;
    }
};

pub const WebStreamRuntime = struct {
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

pub const WebStreams = struct {
    const eq = std.mem.eql;
    const StartRes = enum { sync_ok, async_pending, threw };

    fn makeReadResult(val: V, done: bool) V {
        return Collection.make(false, &.{ str("value"), val, str("done"), boolean(done) });
    }
    fn resolvedRead(val: V, done: bool) V {
        const p = Collection.makePromise();
        PromiseBuiltin.resolvePromise(p.asCol(), makeReadResult(val, done));
        return p;
    }
    fn dropUndef(v: V) V {
        v.drop();
        return .undef;
    }
    fn callAsyncHook(hook_fn: V, reason: V) V {
        if (!hook_fn.isCall()) return resolvedUndef();
        const res = hook_fn.asCall().call(&.{reason.read()});
        if (pending != null) {
            res.drop();
            return rejectedPromise(Flow.caught());
        }
        return wrapVoidPromise(res);
    }
    fn resolvedUndef() V {
        const p = Collection.makePromise();
        PromiseBuiltin.resolvePromise(p.asCol(), .undef);
        return p;
    }
    fn rejectedPromise(reason: V) V {
        const p = Collection.makePromise();
        PromiseBuiltin.rejectPromise(p.asCol(), reason);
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
    fn viewMutSlice(v: V) ?[]u8 {
        if (!v.isCol()) return null;
        return switch (v.asCol().kind) {
            .bytes => v.asCol().data.bytes.?.slice(),
            .typed_array => v.asCol().data.typed_array.?.byteSlice(),
            .data_view => v.asCol().data.data_view.?.slice(),
            else => null,
        };
    }
    fn viewElemSize(v: V) usize {
        return if (v.isCol() and v.asCol().kind == .typed_array) TypedArrayObj.elemSize(v.asCol().data.typed_array.?.elem_kind) else 1;
    }
    fn makeSubView(v: V, byte_len: usize) V {
        return switch (v.asCol().kind) {
            .bytes => Collection.makeBytes(v.asCol().data.bytes.?.subview(0, byte_len)),
            .typed_array => Collection.makeTypedArray(v.asCol().data.typed_array.?.subview(0, byte_len / viewElemSize(v))),
            .data_view => Collection.makeDataView(DataViewObj.initObj(v.asCol().data.data_view.?.storage.retain(), v.asCol().data.data_view.?.byte_offset, v.asCol().data.data_view.?.logical_offset, byte_len)),
            else => unreachable,
        };
    }
    fn queueByteLen(rs: *const WebStreamObj) usize {
        var total: usize = 0;
        for (rs.r_queue.items) |item| if (viewMutSlice(item)) |s| {
            total += s.len;
        };
        return total;
    }
    fn drainBytesInto(rs: *WebStreamObj, dst: []u8) usize {
        var copied: usize = 0;
        while (copied < dst.len and rs.r_queue.items.len > 0) {
            const src = viewMutSlice(rs.r_queue.items[0]).?;
            const take = @min(src.len, dst.len - copied);
            @memcpy(dst[copied..][0..take], src[0..take]);
            copied += take;
            if (take == src.len) rs.r_queue.orderedRemove(0).drop() else rs.r_queue.items[0].replace(BufferBuiltin.makeFromRaw(allocator.dupe(u8, src[take..]) catch @panic("out of memory"), false));
        }
        return copied;
    }
    fn settleByobReqs(list: *std.ArrayList(WebStreamObj.ByobReq), err_opt: ?V, is_cancel: bool) void {
        var reqs = list.*;
        list.* = .empty;
        for (reqs.items) |req| {
            if (err_opt) |e| PromiseBuiltin.rejectPromise(req.promise, e.read()) else PromiseBuiltin.resolvePromise(req.promise, makeReadResult(if (is_cancel or req.is_auto) V.undef else makeSubView(req.view, 0), true));
            req.view.drop();
            req.promise.drop();
        }
        reqs.deinit(allocator);
    }
    fn makeByobReq(rs_col: *Collection) V {
        const rs = rs_col.data.web_stream.?;
        if (!rs.r_is_bytes) return .undef;
        if (rs.r_byob_reqs.items.len == 0) return .nil;
        const head = rs.r_byob_reqs.items[0];
        const obj = WebStreamObj.create(.byob_req);
        obj.owner = rs_col.read().asCol();
        obj.byob_view = head.view.read();
        obj.byob_promise = head.promise.read().asCol();
        return Collection.makeWebStream(obj);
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
        if (!res.isCol() or res.asCol().kind != .promise) {
            res.drop();
            return resolvedUndef();
        }
        defer res.drop();
        const on_f: V = .{ .callable = .{ .code = resolveUndefFn, .arity = 1, .named = 0, .env = null } };
        return PromiseBuiltin.thenMethod(res, &.{on_f});
    }
    fn makeController(kind: WebStreamObj.Kind, owner_col: *Collection) V {
        const ctrl = WebStreamObj.create(kind);
        ctrl.owner = owner_col.read().asCol();
        return Collection.makeWebStream(ctrl);
    }
    fn extractHooks(src: V, comptime keys: []const []const u8, err_msg: []const u8) ?[keys.len]V {
        var out: [keys.len]V = @splat(.undef);
        if (src.isUndef() or src.isNil()) return out;
        if (!src.isCol() or src.asCol().kind != .object) {
            _ = Flow.throwError("TypeError", err_msg);
            return null;
        }
        inline for (keys, 0..) |k, i| {
            if (src.asCol().lookup(k)) |slot| if (!slot.*.isUndef()) {
                if (!slot.*.isCall()) {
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
            const col = ev.asCol();
            const ws = col.data.web_stream.?;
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
            const ws = ev.asCol().data.web_stream.?;
            if (ws.kind == .readable) errorReadable(ws, reason) else WebStreamOps.errorWritable(ws, reason);
        }
        return .undef;
    }
    fn runStartHook(start_fn: V, ctrl_kind: WebStreamObj.Kind, owner: *Collection, env: []const V) StartRes {
        if (!start_fn.isCall()) return .sync_ok;
        const res = start_fn.asCall().call(&.{makeController(ctrl_kind, owner)});
        if (pending != null) {
            res.drop();
            return .threw;
        }
        if (res.isCol() and res.asCol().kind == .promise) {
            attach2(res.asCol(), startOkFn, startErrFn, env);
            res.drop();
            return .async_pending;
        }
        res.drop();
        return .sync_ok;
    }
    fn readableNew(args: []const V) V {
        if (!use_arc) fail("Web Streams require ARC");
        defer Builtins.release(args);
        const src = Builtins.arg(args, 0);
        const hooks = extractHooks(src, &.{ "start", "pull", "cancel" }, "Underlying source must be an object") orelse return .undef;
        var is_bytes = false;
        var auto_alloc: usize = 0;
        if (src.isCol() and src.asCol().kind == .object) {
            if (src.asCol().lookup("type")) |sl| if (!sl.*.isUndef()) {
                if (sl.*.isStr() and eq(u8, sl.asStr().bytes, "bytes")) is_bytes = true else return Flow.throwError("RangeError", "Invalid ReadableStream type");
            };
            if (is_bytes) if (src.asCol().lookup("autoAllocateChunkSize")) |sl| if (!sl.*.isUndef()) {
                if (!sl.*.isNum() or !std.math.isFinite(sl.asNum()) or sl.asNum() < 1.0 or @trunc(sl.asNum()) != sl.asNum()) return Flow.throwError("RangeError", "autoAllocateChunkSize must be a positive integer");
                auto_alloc = @intFromFloat(@min(sl.asNum(), @as(f64, @floatFromInt(BufferBuiltin.max_bytes))));
            };
        }
        const rs = WebStreamObj.create(.readable);
        rs.r_is_bytes = is_bytes;
        rs.r_auto_alloc = auto_alloc;
        const rs_v = Collection.makeWebStream(rs);
        if (!StreamBp.applyWebStrategy(rs, Builtins.arg(args, 1), false, if (is_bytes) 0.0 else 1.0, !is_bytes)) return dropUndef(rs_v);
        if (hooks[1].isCall()) rs.r_pull_fn = hooks[1].read();
        if (hooks[2].isCall()) rs.r_cancel_fn = hooks[2].read();
        const st = runStartHook(hooks[0], .r_ctrl, rs_v.asCol(), &.{rs_v});
        if (st == .threw) return dropUndef(rs_v);
        if (st == .async_pending) return rs_v;
        if (rs.r_pull_fn.isCall() and rs.r_state == .readable and !rs.r_close_requested and StreamBp.readableDesiredSizeNum(rs) > 0.0) {
            Microtasks.enqueue(.{ .callback = Callable.make(startOkFn, 0, 0, &.{rs_v.read()}) });
        } else rs.r_started = true;
        return rs_v;
    }
    fn writableNew(args: []const V) V {
        if (!use_arc) fail("Web Streams require ARC");
        defer Builtins.release(args);
        const hooks = extractHooks(Builtins.arg(args, 0), &.{ "start", "write", "close", "abort" }, "Underlying sink must be an object") orelse return .undef;
        const ws = WebStreamObj.create(.writable);
        const ws_v = Collection.makeWebStream(ws);
        if (!StreamBp.applyWebStrategy(ws, Builtins.arg(args, 1), true, 1.0, true)) return dropUndef(ws_v);
        if (hooks[1].isCall()) ws.w_write_fn = hooks[1].read();
        if (hooks[2].isCall()) ws.w_close_fn = hooks[2].read();
        if (hooks[3].isCall()) ws.w_abort_fn = hooks[3].read();
        const st = runStartHook(hooks[0], .w_ctrl, ws_v.asCol(), &.{ws_v});
        if (st == .threw) return dropUndef(ws_v);
        if (st == .sync_ok) ws.w_started = true;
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
        const ts = WebStreamObj.create(.transform);
        ts.t_readable = rs_v.asCol();
        ts.t_writable = ws_v.asCol();
        const ts_v = Collection.makeWebStream(ts);
        if (!StreamBp.applyWebStrategy(ws, Builtins.arg(args, 1), true, 1.0, true) or !StreamBp.applyWebStrategy(rs, Builtins.arg(args, 2), false, 0.0, true)) return dropUndef(ts_v);
        rs.t_is_transform = true;
        rs.t_backpressure = rs.r_hwm <= 0.0;
        WebStreamOps.attachTransformHooks(ws, rs_v.asCol(), hooks[1], hooks[2]);
        const st = runStartHook(hooks[0], .t_ctrl, rs_v.asCol(), &.{ rs_v, ws_v });
        if (st == .threw) return dropUndef(ts_v);
        if (st == .sync_ok) {
            rs.r_started = true;
            ws.w_started = true;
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
    fn finishCloseReadable(rs: *WebStreamObj, is_cancel: bool) void {
        if (rs.r_state != .readable) return;
        rs.r_state = .closed;
        rs.r_close_requested = true;
        settleReadReqs(&rs.r_read_reqs, null);
        settleByobReqs(&rs.r_byob_reqs, null, is_cancel);
        settleClosedSlot(&rs.r_closed_p, null);
        StreamBp.onReadableEnded(rs);
    }
    fn requestCloseReadable(rs: *WebStreamObj) void {
        if (rs.r_state != .readable or rs.r_close_requested) return;
        rs.r_close_requested = true;
        if (rs.r_queue.items.len == 0) finishCloseReadable(rs, false) else if (rs.r_byob_reqs.items.len > 0) {
            const err = Flow.makeNamedError("TypeError", str("Insufficient bytes to fill view"));
            defer err.drop();
            errorReadable(rs, err);
        }
    }
    fn errorReadable(rs: *WebStreamObj, reason: V) void {
        if (rs.r_state != .readable) return;
        rs.r_state = .errored;
        rs.r_error.replace(reason.read());
        var saved_q = rs.r_queue;
        rs.r_queue = .empty;
        RtHelpers.dropList(&saved_q);
        StreamBp.clearReadableQueueSizes(rs);
        settleReadReqs(&rs.r_read_reqs, reason);
        settleByobReqs(&rs.r_byob_reqs, reason, false);
        settleClosedSlot(&rs.r_closed_p, reason);
        StreamBp.onReadableEnded(rs);
    }
    fn enqueueBytes(rs: *WebStreamObj, raw: []const u8) void {
        const owned = BufferBuiltin.makeFromRaw(allocator.dupe(u8, raw) catch @panic("out of memory"), false);
        if (rs.r_byob_reqs.items.len == 0 and rs.r_queue.items.len == 0 and rs.r_read_reqs.items.len > 0) {
            const p = rs.r_read_reqs.orderedRemove(0);
            defer p.drop();
            return PromiseBuiltin.resolvePromise(p, makeReadResult(owned, false));
        }
        rs.r_queue.append(allocator, owned) catch @panic("out of memory");
        while (rs.r_byob_reqs.items.len > 0 and rs.r_queue.items.len > 0) {
            const head = rs.r_byob_reqs.items[0];
            const dst = viewMutSlice(head.view).?;
            const es = viewElemSize(head.view);
            const take = (@min(queueByteLen(rs), dst.len) / es) * es;
            if (take == 0) break;
            _ = rs.r_byob_reqs.orderedRemove(0);
            _ = drainBytesInto(rs, dst[0..take]);
            PromiseBuiltin.resolvePromise(head.promise, makeReadResult(makeSubView(head.view, take), false));
            head.view.drop();
            head.promise.drop();
        }
    }
    fn enqueueChunk(rs: *WebStreamObj, chunk: V) void {
        _ = StreamBp.enqueueReadableChunk(rs, chunk, false);
    }
    fn pullDoneOk(frame: Frame) V {
        defer Builtins.release(frame.args);
        const rs_col = frame.env[0].asCol();
        const rs = rs_col.data.web_stream.?;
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
        const rs = frame.env[0].asCol().data.web_stream.?;
        rs.r_pulling = false;
        errorReadable(rs, reason);
        return .undef;
    }
    fn callPullIfNeeded(rs_col: *Collection) void {
        const rs = rs_col.data.web_stream.?;
        if (rs.tee) |t| return WebStreamOps.teePull(t);
        if (rs.t_is_transform) return StreamBp.onReadableDrained(rs_col);
        if (!rs.r_pull_fn.isCall() or !StreamBp.shouldPullReadable(rs)) return;
        if (rs.r_pulling) {
            rs.r_pull_again = true;
            return;
        }
        while (rs.r_pull_fn.isCall() and StreamBp.shouldPullReadable(rs)) {
            rs.r_pulling = true;
            const pull_fn = rs.r_pull_fn.read();
            defer pull_fn.drop();
            const res = pull_fn.asCall().call(&.{makeController(.r_ctrl, rs_col)});
            if (pending != null) {
                res.drop();
                const err = Flow.caught();
                defer err.drop();
                rs.r_pulling = false;
                errorReadable(rs, err);
                return;
            }
            if (res.isCol() and res.asCol().kind == .promise) {
                attach2(res.asCol(), pullDoneOk, pullDoneErr, &.{.{ .collection = rs_col }});
                res.drop();
                return;
            }
            res.drop();
            rs.r_pulling = false;
            if (!rs.r_pull_again) break;
            rs.r_pull_again = false;
        }
    }
    fn guardMembers(name: []const u8, members: []const []const u8, msg: []const u8) V {
        for (members) |m| if (eq(u8, name, m)) fail(msg);
        return .undef;
    }
    fn getProperty(ws: *WebStreamObj, name: []const u8) V {
        return switch (ws.kind) {
            .readable => if (eq(u8, name, "locked")) boolean(ws.r_locked) else guardMembers(name, &.{ "getReader", "cancel", "pipeTo", "pipeThrough", "tee" }, "ReadableStream methods require direct calls"),
            .writable => if (eq(u8, name, "locked")) boolean(ws.w_locked) else guardMembers(name, &.{ "getWriter", "abort", "close" }, "WritableStream methods require direct calls"),
            .transform, .compression, .decompression => if (eq(u8, name, "readable")) ws.t_readable.?.read() else if (eq(u8, name, "writable")) ws.t_writable.?.read() else .undef,
            .reader => if (eq(u8, name, "closed")) WebStreamOps.getClosedPromise(ws, false) else guardMembers(name, &.{ "read", "cancel", "releaseLock" }, "ReadableStreamReader methods require direct calls"),
            .writer => if (eq(u8, name, "closed")) WebStreamOps.getClosedPromise(ws, true) else if (eq(u8, name, "ready")) StreamBp.writerReadyPromise(ws) else if (eq(u8, name, "desiredSize")) (if (ws.owner) |o| StreamBp.writableDesiredSizeVal(o.data.web_stream.?) else Flow.throwError("TypeError", "Writer lock was released")) else guardMembers(name, &.{ "write", "close", "abort", "releaseLock" }, "WritableStreamDefaultWriter methods require direct calls"),
            .r_ctrl => if (eq(u8, name, "desiredSize")) (if (ws.owner) |o| StreamBp.readableDesiredSizeVal(o.data.web_stream.?) else V.nil) else if (eq(u8, name, "byobRequest")) (if (ws.owner) |o| makeByobReq(o) else V.nil) else guardMembers(name, &.{ "enqueue", "close", "error" }, "ReadableStreamController methods require direct calls"),
            .t_ctrl => if (eq(u8, name, "desiredSize")) (if (ws.owner) |o| StreamBp.readableDesiredSizeVal(o.data.web_stream.?) else V.nil) else guardMembers(name, &.{ "enqueue", "error", "terminate" }, "TransformStreamDefaultController methods require direct calls"),
            .w_ctrl => guardMembers(name, &.{"error"}, "WritableStreamDefaultController methods require direct calls"),
            .byob_req => if (eq(u8, name, "view")) (if (ws.byob_view.isUndef()) V.nil else ws.byob_view.read()) else guardMembers(name, &.{ "respond", "respondWithNewView" }, "ReadableStreamBYOBRequest methods require direct calls"),
        };
    }
    fn method(comptime name: []const u8, base: V, args: []const V) V {
        const col = base.asCol();
        const ws = col.data.web_stream.?;
        if (comptime eq(u8, name, "getReader")) return WebStreamOps.acquireReader(col, Builtins.arg(args, 0));
        if (comptime eq(u8, name, "getWriter")) return WebStreamOps.acquireLock(col, true);
        if (comptime eq(u8, name, "pipeThrough")) return WebStreamOps.pipeThrough(col, args);
        if (comptime eq(u8, name, "pipeTo")) return WebStreamOps.pipeTo(col, args);
        if (comptime eq(u8, name, "tee")) return WebStreamOps.tee(col);
        if (comptime eq(u8, name, "read")) return WebStreamOps.readerReadWithView(col, Builtins.arg(args, 0));
        if (comptime eq(u8, name, "write")) return WebStreamOps.writerWrite(col, Builtins.arg(args, 0));
        if (comptime eq(u8, name, "enqueue")) return WebStreamOps.ctrlEnqueue(ws, Builtins.arg(args, 0));
        if (comptime eq(u8, name, "terminate")) return WebStreamOps.ctrlTerminate(ws);
        if (comptime eq(u8, name, "error")) return WebStreamOps.ctrlError(ws, Builtins.arg(args, 0));
        if (comptime eq(u8, name, "cancel")) return WebStreamOps.cancelDispatch(col, Builtins.arg(args, 0));
        if (comptime eq(u8, name, "close")) return WebStreamOps.closeDispatch(col);
        if (comptime eq(u8, name, "abort")) return WebStreamOps.abortDispatch(col, Builtins.arg(args, 0));
        if (comptime eq(u8, name, "releaseLock")) return WebStreamOps.releaseLock(ws);
        if (comptime eq(u8, name, "respond")) return WebStreamOps.byobRespondOp(ws, Builtins.arg(args, 0), false);
        if (comptime eq(u8, name, "respondWithNewView")) return WebStreamOps.byobRespondOp(ws, Builtins.arg(args, 0), true);
        fail("unsupported WebStream method");
    }
};
