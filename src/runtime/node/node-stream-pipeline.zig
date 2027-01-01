// Native node:stream runtime scheduler, pipeline(), and finished().
// @jex-rt:begin
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const Microtasks = _zls.Microtasks;
const NodeStream = _zls.NodeStream;
const NodeStreamObj = _zls.NodeStreamObj;
const NodeStreamOps = _zls.NodeStreamOps;
const PromiseBuiltin = _zls.PromiseBuiltin;
const RtHelpers = _zls.RtHelpers;
const StreamBp = _zls.StreamBp;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const StreamRuntime = struct {
    const Kind = enum {
        drain,
        end_readable,
        finalize_writable,
        emit_drain,
        emit_error,
        emit_close,
        callback,
    };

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
        schedule(.{
            .kind = .callback,
            .target = cb.read(),
            .arg = arg0 orelse .undef,
            .has_arg = arg0 != null,
        });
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
            .callback => {
                if (task.has_arg) {
                    task.target.asCall().call(&.{task.arg.read()}).drop();
                } else {
                    task.target.asCall().call(&.{}).drop();
                }
            },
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

pub const StreamPipeline = struct {
    fn prematureOrErr(s: *const NodeStreamObj) V {
        if (!s.errored.isUndef()) {
            return s.errored.read();
        }
        return NodeStream.makeCodeError("Error", "ERR_STREAM_PREMATURE_CLOSE", "Premature close");
    }

    fn addOnce(
        s: *NodeStreamObj,
        ev: []const u8,
        code: *const fn (Frame) V,
        arity: usize,
        env: []const V,
    ) void {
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
                for (payload.asCol().items) |sv| {
                    NodeStream.destroyInternal(sv.asCol(), .undef);
                }
            }
            if (is_promise) {
                PromiseBuiltin.rejectPromise(target.asCol(), err);
            } else {
                target.asCall().call(&.{err}).drop();
            }
            return;
        }
        if (is_promise) {
            PromiseBuiltin.resolvePromise(target.asCol(), .undef);
        } else {
            target.asCall().call(&.{.nil}).drop();
        }
    }

    fn sharedErrFn(frame: Frame) V {
        defer frame.releaseExtra(1);
        const ev = Builtins.arg(frame.args, 0);
        settleCommon(
            frame.env[0].asCol(),
            if (ev.isUndef() or ev.isNil()) Flow.makeNamedError(
                "Error",
                str("Stream error"),
            ) else ev,
            frame.env[1].asBool(),
        );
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
            settleCommon(
                st,
                blk: {
                    const done: bool = if (s.isWritable())
                        s.writable_finished
                    else
                        s.readable_ended;
                    break :blk if (done) null else prematureOrErr(s);
                },
                true,
            );
            return .undef;
        }
        if (s.destroyed and !(s.readable_ended and (!s.isWritable() or s.writable_finished))) {
            settleCommon(st, prematureOrErr(s), true);
        }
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
            if (err_opt) |err| {
                PromiseBuiltin.rejectPromise(p.asCol(), err);
            } else {
                PromiseBuiltin.resolvePromise(p.asCol(), .undef);
            }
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
            if (args.len < 2 or !args[args.len - 1].isCall()) {
                return rejectOrThrow(
                    false,
                    "ERR_INVALID_ARG_TYPE",
                    "The \"callback\" argument must be of type function",
                );
            }
            cb_opt = args[args.len - 1];
            list = args[0 .. args.len - 1];
        }
        if (list.len == 1 and list[0].isCol() and list[0].asCol().kind == .array) {
            list = list[0].asCol().items;
        }
        if (list.len < 2) {
            return rejectOrThrow(is_promise, "ERR_MISSING_ARGS", "Pipeline requires at least 2 streams");
        }
        for (list, 0..) |sv, idx| {
            if (!sv.isCol() or sv.asCol().kind != .node_stream) {
                return rejectOrThrow(
                    is_promise,
                    "ERR_INVALID_ARG_TYPE",
                    "Pipeline arguments must be streams",
                );
            }
            const ns = sv.asCol().data.node_stream.?;
            if (idx + 1 < list.len and !ns.isReadable()) {
                return rejectOrThrow(
                    is_promise,
                    "ERR_INVALID_ARG_TYPE",
                    "Pipeline source stream must be readable",
                );
            }
            if (idx > 0 and !ns.isWritable()) {
                return rejectOrThrow(
                    is_promise,
                    "ERR_INVALID_ARG_TYPE",
                    "Pipeline destination stream must be writable",
                );
            }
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
        const st = Collection.make(true, &.{
            boolean(false),
            target.read(),
            boolean(is_promise),
            Collection.make(true, arr_buf),
        });
        defer st.drop();
        for (list, 0..) |sv, idx| {
            const is_last = idx + 1 == list.len;
            const ns = sv.asCol().data.node_stream.?;
            addOnce(ns, "error", sharedErrFn, 1, &.{ st.read(), boolean(true) });
            addOnce(ns, "close", pipeCloseFn, 0, &.{ st.read(), Builtins.size(idx), boolean(is_last) });
            if (is_last and (!ns.emit_close or (ns.isWritable() and ns.isReadable()))) {
                addOnce(
                    ns,
                    if (ns.isWritable()) "finish" else "end",
                    pipeDoneFn,
                    0,
                    &.{st.read()},
                );
            }
        }
        var i: usize = 0;
        while (i + 1 < list.len) : (i += 1) {
            NodeStreamOps.pipeInternal(list[i].asCol(), list[i + 1].asCol(), true);
        }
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
        if ((check_r and !s.readable_ended) or (check_w and !s.writable_finished)) {
            return .undef;
        }
        const wait_close = s.emit_close and (!s.isReadable() or !s.isWritable() or (check_r and check_w));
        if (!wait_close or s.closed) settleCommon(st, null, false);
        return .undef;
    }

    fn finCloseFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const st = frame.env[0].asCol();
        if (st.items[0].asBool()) return .undef;
        const s = st.items[3].asCol().data.node_stream.?;
        const ok = (!st.items[4].asBool() or s.readable_ended) and
            (!st.items[5].asBool() or s.writable_finished);
        const err_opt: ?V = b341: {
            if (st.items[6].asBool() and !s.errored.isUndef()) {
                break :b341 s.errored.read();
            } else if (ok) {
                break :b341 null;
            } else {
                break :b341 NodeStream.makeCodeError("Error", "ERR_STREAM_PREMATURE_CLOSE", "Premature close");
            }
        };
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
        const opt_v: V = b360: {
            if (is_promise) {
                break :b360 Builtins.arg(args, 1);
            } else if (args.len >= 3) {
                break :b360 args[1];
            } else {
                break :b360 .undef;
            }
        };
        const cb_opt: ?V = b361: {
            if (is_promise) {
                break :b361 null;
            } else if (args.len >= 3) {
                break :b361 args[2];
            } else if (args.len == 2) {
                break :b361 args[1];
            } else {
                break :b361 null;
            }
        };
        if (!is_promise and (cb_opt == null or !cb_opt.?.isCall())) {
            return rejectOrThrow(
                false,
                "ERR_INVALID_ARG_TYPE",
                "The \"callback\" argument must be of type function",
            );
        }
        if (!sv.isCol() or sv.asCol().kind != .node_stream) {
            return rejectOrThrow(
                is_promise,
                "ERR_INVALID_ARG_TYPE",
                "The \"stream\" argument must be a stream",
            );
        }
        const s = sv.asCol().data.node_stream.?;
        const check_r = NodeStream.optBool(opt_v, "readable", s.isReadable());
        const check_w = NodeStream.optBool(opt_v, "writable", s.isWritable());
        const check_err = NodeStream.optBool(opt_v, "error", true);
        const noop: V = if (is_promise) .undef else V.makeCall(.{
            .code = finCleanupFn,
            .arity = 0,
            .named = 0,
            .env = null,
        });
        if (check_err and !s.errored.isUndef()) {
            return settleImmediate(is_promise, cb_opt, s.errored.read(), noop);
        }
        const wait_close = s.emit_close and (!s.isReadable() or !s.isWritable() or (check_r and check_w));
        if ((!check_r or s.readable_ended) and
            (!check_w or s.writable_finished) and
            (!wait_close or s.closed))
        {
            return settleImmediate(is_promise, cb_opt, null, noop);
        }
        if (s.closed or s.destroyed) {
            return settleImmediate(
                is_promise,
                cb_opt,
                NodeStream.makeCodeError("Error", "ERR_STREAM_PREMATURE_CLOSE", "Premature close"),
                noop,
            );
        }
        noop.drop();
        const target = if (is_promise) Collection.makePromise() else cb_opt.?.read();
        const st = Collection.make(true, &.{
            boolean(false),
            target.read(),
            boolean(is_promise),
            sv.read(),
            boolean(check_r),
            boolean(check_w),
            boolean(check_err),
        });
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
// @jex-rt:end
