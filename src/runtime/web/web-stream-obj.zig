// Native WHATWG Web Streams core object state, tee state, runtime tracking, and low-level helpers.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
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
const boolean = _zls.boolean;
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
        if (self.reader_col) |c| {
            if (c.reaches(target)) return true;
        }

        for (self.reasons) |v|
            if (v.storage()) |n|
                if (n.reaches(target))
                    return true;
        return false;
    }
};

pub const WebStreamObj = struct {
    const Kind =
        enum {
            readable,
            writable,
            transform,
            compression,
            decompression,
            reader,
            writer,
            r_ctrl,
            w_ctrl,
            t_ctrl,
            byob_req,
        };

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
            if (@hasField(@TypeOf(req), "view")) {
                req.view.drop();
            } else {
                req.chunk.drop();
            }

            req.promise.drop();
        }

        saved.deinit(allocator);
    }

    fn clearCallbacks(self: *WebStreamObj) void {
        var saved_reqs = self.r_read_reqs;
        self.r_read_reqs = .empty;
        const singles =
            [_]V{
                self.r_error,
                self.r_pull_fn,
                self.r_cancel_fn,
                self.r_size_fn,
                self.w_error,
                self.w_write_fn,
                self.w_close_fn,
                self.w_abort_fn,
                self.w_size_fn,
                self.byob_view,
            };
        inline for (
            .{
                &self.r_error,
                &self.r_pull_fn,
                &self.r_cancel_fn,
                &self.r_size_fn,
                &self.w_error,
                &self.w_write_fn,
                &self.w_close_fn,
                &self.w_abort_fn,
                &self.w_size_fn,
                &self.byob_view,
            },
        ) |slot| slot.* = .undef;
        const cols =
            [_]?*Collection{
                self.r_closed_p,
                self.w_closed_p,
                self.w_ready_p,
                self.t_bp_change_p,
                self.t_readable,
                self.t_writable,
                self.owner,
                self.byob_promise,
            };
        inline for (
            .{
                &self.r_closed_p,
                &self.w_closed_p,
                &self.w_ready_p,
                &self.t_bp_change_p,
                &self.t_readable,
                &self.t_writable,
                &self.owner,
                &self.byob_promise,
            },
        ) |slot| slot.* = null;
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
        if (std.mem.indexOfScalar(*WebStreamObj, WebStreamRuntime.all_ws.items, self)) |idx| {
            _ = WebStreamRuntime.all_ws.swapRemove(idx);
        }

        self.clearCallbacks();
        allocator.destroy(self);
    }

    fn reaches(self: *const WebStreamObj, target: *Collection) bool {
        const singles =
            [_]V{
                self.r_error,
                self.r_pull_fn,
                self.r_cancel_fn,
                self.r_size_fn,
                self.w_error,
                self.w_write_fn,
                self.w_close_fn,
                self.w_abort_fn,
                self.w_size_fn,
                self.byob_view,
            };
        if (RtHelpers.reachesLists(.{ singles[0..], self.r_queue.items }, target)) return true;
        for ([_]?*Collection{ self.t_readable, self.t_writable, self.owner, self.byob_promise }) |c_opt|
            if (c_opt) |c|
                if (c.reaches(target))
                    return true;
        for (self.r_byob_reqs.items) |req|
            if (req.view.storage()) |n|
                if (n.reaches(target))
                    return true;
        for (self.w_queue.items) |req|
            if (req.chunk.storage()) |n|
                if (n.reaches(target))
                    return true;
        return if (self.tee) |t|
            t.reaches(target)
        else
            false;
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

pub const WebStreamHelpers = struct {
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
        if (err_opt) |e| {
            rejectHandled(cp, e.read());
        } else {
            PromiseBuiltin.resolvePromise(cp, .undef);
        }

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
        return if (v.isCol() and v.asCol().kind == .typed_array)
            TypedArrayObj.elemSize(v.asCol().data.typed_array.?.elem_kind)
        else
            1;
    }

    fn makeSubView(v: V, byte_len: usize) V {
        return switch (v.asCol().kind) {
            .bytes => Collection.makeBytes(v.asCol().data.bytes.?.subview(0, byte_len)),
            .typed_array => Collection.makeTypedArray(v.asCol().data.typed_array.?.subview(
                0,
                byte_len / viewElemSize(v),
            )),
            .data_view => Collection.makeDataView(DataViewObj.initObj(
                v.asCol().data.data_view.?.storage.retain(),
                v.asCol().data.data_view.?.byte_offset,
                v.asCol().data.data_view.?.logical_offset,
                byte_len,
            )),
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
            if (take == src.len) {
                rs.r_queue.orderedRemove(0).drop();
            } else {
                rs.r_queue.items[0].replace(BufferBuiltin.makeFromRaw(
                    allocator.dupe(u8, src[take..]) catch @panic("out of memory"),
                    false,
                ));
            }
        }

        return copied;
    }

    fn settleByobReqs(list: *std.ArrayList(WebStreamObj.ByobReq), err_opt: ?V, is_cancel: bool) void {
        var reqs = list.*;
        list.* = .empty;
        for (reqs.items) |req| {
            if (err_opt) |e| {
                PromiseBuiltin.rejectPromise(req.promise, e.read());
            } else {
                PromiseBuiltin.resolvePromise(req.promise, makeReadResult(if (is_cancel or req.is_auto)
                    V.undef
                else
                    makeSubView(req.view, 0), true));
            }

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
            if (err_opt) |e| {
                PromiseBuiltin.rejectPromise(p, e.read());
            } else {
                PromiseBuiltin.resolvePromise(p, makeReadResult(.undef, true));
            }

            p.drop();
        }

        reqs.deinit(allocator);
    }

    fn dupEnv(borrowed: []const V, buf: *[4]V) []const V {
        for (borrowed, 0..) |v, i| buf[i] = v.read();
        return buf[0..borrowed.len];
    }

    fn attach2(
        p_col: *Collection,
        f_ok: *const fn (Frame) V,
        f_err: *const fn (Frame) V,
        borrowed_env: []const V,
    ) void {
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
        const on_f: V = V.makeCall(.{ .code = resolveUndefFn, .arity = 1, .named = 0, .env = null });
        return PromiseBuiltin.thenMethod(res, &.{on_f});
    }
};
