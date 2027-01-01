// Native node:events async iterator on() and emitter prototype (NodeEventsExtraOn).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const AsyncIterOps = _zls.AsyncIterOps;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const CallableProps = _zls.CallableProps;
const Collection = _zls.Collection;
const EventEmitterObj = _zls.EventEmitterObj;
const EventKey = _zls.EventKey;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const GeneratorOps = _zls.GeneratorOps;
const NodeEvents = _zls.NodeEvents;
const NodeEventsExtra = _zls.NodeEventsExtra;
const PromiseBuiltin = _zls.PromiseBuiltin;
const RtHelpers = _zls.RtHelpers;
const SymbolRuntime = _zls.SymbolRuntime;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end

pub const NodeEventsExtraOn = struct {
    const OnSignalOpt = NodeEventsExtra.OnSignalOpt;

    const errArg = NodeEventsExtra.errArg;
    pub fn parseOnSignal(opts: V) OnSignalOpt {
        if (opts.isUndef() or opts.isNil()) return .none;

        if (!opts.isCol() or opts.asCol().kind != .object)
            return .{ .invalid = "The \"options\" argument must be of type object" };

        const sig_slot = opts.asCol().lookup("signal") orelse return .none;

        if (sig_slot.*.isUndef() or sig_slot.*.isNil()) return .none;

        if (!sig_slot.*.isCol() or sig_slot.asCol().kind != .abort_signal)
            return .{ .invalid = "The \"options.signal\" property must be an instance of AbortSignal" };

        return .{ .signal = sig_slot.asCol() };
    }

    pub fn makeAbortErr(reason: V) V {
        const err_v = if (!reason.isUndef())
            Collection.make(
                false,
                &.{
                    str("name"),
                    str("AbortError"),
                    str("message"),
                    str("The operation was aborted"),
                    str("code"),
                    str("ABORT_ERR"),
                    str("cause"),
                    reason,
                },
            )
        else
            Collection.make(
                false,
                &.{
                    str("name"),
                    str("AbortError"),
                    str("message"),
                    str("The operation was aborted"),
                    str("code"),
                    str("ABORT_ERR"),
                },
            );
        err_v.asCol().is_error = true;

        return err_v;
    }

    pub fn selfAsyncIterThunk(frame: Frame) V {
        defer Builtins.release(frame.args);

        return frame.receiver.read();
    }

    pub fn failOnState(st: *Collection, err: V) void {
        const waiters = st.items[1].asCol();
        if (waiters.items.len > 0) {
            const old_waiters = waiters.takeItems();
            defer allocator.free(old_waiters);
            for (old_waiters) |w| {
                PromiseBuiltin.rejectPromise(w.asCol(), err.read());
                w.drop();
            }
            err.drop();
            return;
        }
        st.items[3].replace(err);
        st.items[4] = boolean(true);
    }

    pub fn clearOnQueues(st: *Collection) void {
        if (st.items[4].asBool()) {
            st.items[4] = boolean(false);
            st.items[3].replace(.undef);
        }
        const queue = st.items[0].asCol();
        if (queue.items.len > 0) {
            const old_q = queue.takeItems();
            defer allocator.free(old_q);
            for (old_q) |item| item.drop();
        }
        const waiters = st.items[1].asCol();
        if (waiters.items.len > 0) {
            const old_w = waiters.takeItems();
            defer allocator.free(old_w);
            for (old_w) |w| {
                PromiseBuiltin.resolvePromise(w.asCol(), GeneratorOps.makeIterResult(.undef, true));
                w.drop();
            }
        }
    }

    pub fn onEventThunk(frame: Frame) V {
        const st = frame.env[0].asCol();
        if (st.items[2].asBool()) {
            Builtins.release(frame.args);
            return .undef;
        }
        const row = Collection.make(true, frame.args);
        const waiters = st.items[1].asCol();
        if (waiters.items.len > 0) {
            const p_v = waiters.items[0];
            std.mem.copyForwards(V, waiters.items[0 .. waiters.items.len - 1], waiters.items[1..]);
            waiters.resizeItems(waiters.items.len - 1);
            defer p_v.drop();
            PromiseBuiltin.resolvePromise(p_v.asCol(), GeneratorOps.makeIterResult(row, false));
            return .undef;
        }
        st.items[0].asCol().pushItem(row);
        return .undef;
    }

    pub fn onErrThunk(frame: Frame) V {
        const st = frame.env[0].asCol();
        if (st.items[2].asBool()) {
            Builtins.release(frame.args);
            return .undef;
        }
        st.items[2] = boolean(true);
        const err = Builtins.arg(frame.args, 0).read();
        Builtins.release(frame.args);
        failOnState(st, err);
        return .undef;
    }

    pub fn onAbortThunk(frame: Frame) V {
        defer frame.releaseExtra(1);
        const ev = Builtins.arg(frame.args, 0);
        defer ev.drop();
        const st = frame.env[0].asCol();
        if (st.items[2].asBool()) return .undef;
        st.items[2] = boolean(true);
        var reason: V = .undef;
        if (ev.isCol() and ev.asCol().kind == .web_event) {
            const tgt = ev.asCol().data.web_event.?.target;
            if (tgt.isCol() and tgt.asCol().kind == .abort_signal) {
                reason = tgt.asCol().data.abort_signal.?.reason.read();
            }
        }
        failOnState(st, makeAbortErr(reason));
        return .undef;
    }

    pub fn onCleanup(env: []const V) void {
        const emitter = env[1];
        const ev_val = env[2];
        const on_ev = env[3];
        const on_err = env[4];
        const sig_v = env[5];
        const on_abort = env[6];
        if (NodeEvents.unwrapEmitterCol(emitter)) |ec| {
            const key = EventKey.fromV(ev_val);
            defer key.deinit();
            const ee = ec.data.event_emitter.?;
            ee.removeListener(emitter, key, on_ev);
            if (on_err.isCall()) ee.removeListener(emitter, EventKey.strRef("error"), on_err);
        } else if (emitter.isCol()) {
            const ev_name = ev_val.asStr().bytes;
            if (emitter.asCol().kind == .event_target) {
                emitter.asCol().data.event_target.?.removeEntry(ev_name, on_ev);
            } else if (emitter.asCol().kind == .abort_signal) {
                emitter.asCol().data.abort_signal.?.removeListener(ev_name, on_ev);
            }
        }
        if (sig_v.isCol() and sig_v.asCol().kind == .abort_signal and on_abort.isCall()) {
            sig_v.asCol().data.abort_signal.?.removeListener("abort", on_abort);
        }
    }

    pub fn onNextThunk(frame: Frame) V {
        defer Builtins.release(frame.args);
        const st = frame.env[0].asCol();
        const queue = st.items[0].asCol();
        if (queue.items.len > 0) {
            const val = queue.items[0];
            std.mem.copyForwards(V, queue.items[0 .. queue.items.len - 1], queue.items[1..]);
            queue.resizeItems(queue.items.len - 1);
            return AsyncIterOps.resolvedResult(val, false);
        }

        if (st.items[4].asBool()) {
            st.items[4] = boolean(false);
            const err = st.items[3];
            st.items[3] = .undef;
            onCleanup(frame.env);
            if (pending != null) {
                err.drop();
                return .undef;
            }
            return AsyncIterOps.rejectedPromise(err);
        }

        if (st.items[2].asBool()) {
            onCleanup(frame.env);
            if (pending != null) return .undef;
            return AsyncIterOps.resolvedResult(.undef, true);
        }
        const p = Collection.makePromise();
        st.items[1].asCol().pushItem(p.read());
        return p;
    }

    pub fn onReturnThunk(frame: Frame) V {
        defer Builtins.release(frame.args);
        const st = frame.env[0].asCol();
        st.items[2] = boolean(true);
        onCleanup(frame.env);
        clearOnQueues(st);
        if (pending != null) return .undef;
        return AsyncIterOps.resolvedResult(Builtins.arg(frame.args, 0).read(), true);
    }

    pub fn onThrowThunk(frame: Frame) V {
        defer Builtins.release(frame.args);
        const st = frame.env[0].asCol();
        st.items[2] = boolean(true);
        onCleanup(frame.env);
        clearOnQueues(st);
        if (pending != null) return .undef;
        return AsyncIterOps.rejectedPromise(Builtins.arg(frame.args, 0).read());
    }

    pub fn makeOnMethod(
        func: *const fn (Frame) V,
        arity: usize,
        st: V,
        emitter: V,
        ev_val: V,
        on_event: V,
        on_err: V,
        sig_v: V,
        on_abort: V,
    ) V {
        return Callable.make(
            func,
            arity,
            0,
            &.{
                st.read(),
                emitter.read(),
                ev_val.read(),
                on_event.read(),
                on_err.read(),
                sig_v.read(),
                on_abort.read(),
            },
        );
    }

    pub fn makeOnIterObj(next_fn: V, ret_fn: V, throw_fn: V) V {
        if (comptime feat.symbol) {
            const sym = SymbolRuntime.makeWellKnown(
                SymbolRuntime.ASYNC_ITERATOR_ID,
                "Symbol.asyncIterator",
            );
            const self_fn = Callable.make(selfAsyncIterThunk, 0, 0, &.{});
            return Collection.make(
                false,
                &.{ str("next"), next_fn, str("return"), ret_fn, str("throw"), throw_fn, sym, self_fn },
            );
        }
        return Collection.make(
            false,
            &.{ str("next"), next_fn, str("return"), ret_fn, str("throw"), throw_fn },
        );
    }

    pub fn onAsync(args: []const V) V {
        if (comptime !feat.async_rt) {
            Builtins.release(args);
            fail("events.on requires async runtime");
        } else {
            if (!use_arc) fail("EventEmitter requires ARC");
            defer Builtins.release(args);
            const tv = Builtins.arg(args, 0);
            const ee_col = NodeEvents.unwrapEmitterCol(tv);
            const is_target = tv.isCol() and (tv.asCol().kind == .event_target or
                tv.asCol().kind == .abort_signal);
            if (ee_col == null and !is_target)
                return errArg("The \"emitter\" argument must be an instance of EventEmitter or EventTarget");
            var sig_col: ?*Collection = null;
            switch (parseOnSignal(Builtins.arg(args, 2))) {
                .none => {},
                .signal => |sc| {
                    if (sc.data.abort_signal.?.aborted) {
                        pending = makeAbortErr(sc.data.abort_signal.?.reason.read());
                        return .undef;
                    }
                    sig_col = sc;
                },
                .invalid => |msg| return errArg(msg),
            }
            const st = Collection.make(
                true,
                &.{
                    Collection.make(true, &.{}),
                    Collection.make(true, &.{}),
                    boolean(false),
                    .undef,
                    boolean(false),
                },
            );
            defer st.drop();
            const on_event = Callable.make(onEventThunk, 0, 0, &.{st.read()});
            defer on_event.drop();
            var on_err: V = .undef;
            defer on_err.drop();
            var on_abort: V = .undef;
            defer on_abort.drop();
            var ev_val: V = .undef;
            defer ev_val.drop();
            const target_col = ee_col orelse tv.asCol();
            switch (target_col.kind) {
                .event_emitter => {
                    const key = EventKey.fromV(Builtins.arg(args, 1));
                    defer key.deinit();
                    ev_val = key.toV();
                    const ee = target_col.data.event_emitter.?;
                    if (key.isStr("error")) {
                        ee.addListener(tv, target_col, key, on_event, false, false, 0);
                    } else {
                        const pid = NodeEvents.next_pair_id;
                        NodeEvents.next_pair_id += 1;
                        on_err = Callable.make(onErrThunk, 1, 0, &.{st.read()});
                        ee.addListener(tv, target_col, key, on_event, false, false, pid);
                        if (pending == null) {
                            ee.addListener(
                                tv,
                                target_col,
                                EventKey.strRef("error"),
                                on_err,
                                true,
                                false,
                                pid,
                            );
                        }
                    }
                    if (pending != null) {
                        ee.removeListener(tv, key, on_event);
                        return .undef;
                    }
                },
                .event_target, .abort_signal => {
                    const ev_name = RtHelpers.toWebString(Builtins.arg(args, 1));
                    defer allocator.free(ev_name);
                    ev_val = RtHelpers.makeStr(ev_name);
                    if (target_col.kind == .event_target) {
                        target_col.data.event_target.?.addEntry(target_col, ev_name, on_event, false);
                    } else {
                        target_col.data.abort_signal.?.addListener(target_col, ev_name, on_event, false);
                    }
                },
                else => unreachable,
            }
            if (sig_col) |sc| {
                on_abort = Callable.make(onAbortThunk, 1, 0, &.{st.read()});
                sc.data.abort_signal.?.addListener(sc, "abort", on_abort, true);
            }
            const sig_v: V = if (sig_col) |sc| V.makeCol(sc) else .undef;
            const next_fn = makeOnMethod(onNextThunk, 0, st, tv, ev_val, on_event, on_err, sig_v, on_abort);
            const ret_fn = makeOnMethod(
                onReturnThunk,
                1,
                st,
                tv,
                ev_val,
                on_event,
                on_err,
                sig_v,
                on_abort,
            );
            const throw_fn = makeOnMethod(
                onThrowThunk,
                1,
                st,
                tv,
                ev_val,
                on_event,
                on_err,
                sig_v,
                on_abort,
            );
            return makeOnIterObj(next_fn, ret_fn, throw_fn);
        }
    }

    pub var emitter_proto: ?*Collection = null;

    pub fn attachEmitterOn(obj: *Collection) *Collection {
        if (obj.lookup("\x00ee")) |sl| {
            if (sl.*.isCol() and sl.asCol().kind == .event_emitter) return sl.asCol();
        }
        if (!use_arc) fail("EventEmitter requires ARC");
        const ee = EventEmitterObj.create();
        ee.max_listeners = NodeEvents.default_max_listeners;
        const ee_v = Collection.makeEventEmitter(ee);
        CallableProps.appendRaw(obj, str("\x00ee"), ee_v);
        return ee_v.asCol();
    }

    pub fn ensureEmitterCol(v: V) ?*Collection {
        if (v.isCol()) {
            if (v.asCol().kind == .event_emitter) return v.asCol();
            if (v.asCol().kind == .object) return attachEmitterOn(v.asCol());
            return null;
        }
        if (v.isCall()) return attachEmitterOn(CallableProps.ensureProps(v.asCall()));
        return null;
    }

    pub fn makeProtoMethod(comptime name: []const u8, arity: u16) V {
        const S = struct {
            fn run(frame: Frame) V {
                defer Builtins.release(frame.args);
                const ee_col = ensureEmitterCol(frame.receiver) orelse
                    return Flow.throwError(
                        "TypeError",
                        "EventEmitter method called on incompatible receiver",
                    );
                return NodeEvents.emitterSubMethod(name, frame.receiver, V.makeCol(ee_col), frame.args);
            }
        };
        return V.makeCall(.{ .code = S.run, .arity = arity, .named = 0, .env = null });
    }

    pub fn ensureEmitterProto() *Collection {
        if (emitter_proto) |p| return p;
        const col = Collection.make(false, &.{}).asCol();
        const on_fn = makeProtoMethod("on", 2);
        const off_fn = makeProtoMethod("off", 2);
        CallableProps.appendRaw(col, str("on"), on_fn);
        CallableProps.appendRaw(col, str("addListener"), on_fn.read());
        CallableProps.appendRaw(col, str("off"), off_fn);
        CallableProps.appendRaw(col, str("removeListener"), off_fn.read());
        inline for (.{
            .{ "once", 2 },               .{ "prependListener", 2 }, .{ "prependOnceListener", 2 },
            .{ "removeAllListeners", 1 }, .{ "emit", 1 },            .{ "listeners", 1 },
            .{ "rawListeners", 1 },       .{ "listenerCount", 1 },   .{ "eventNames", 0 },
            .{ "setMaxListeners", 1 },    .{ "getMaxListeners", 0 },
        }) |spec| {
            CallableProps.appendRaw(col, str(spec[0]), makeProtoMethod(spec[0], spec[1]));
        }
        emitter_proto = col;
        return col;
    }

    pub fn emitterProto(args: []const V) V {
        defer Builtins.release(args);
        return V.makeCol(ensureEmitterProto()).read();
    }

    pub fn lookupProtoMethod(name: []const u8) V {
        const col = ensureEmitterProto();
        if (col.lookup(name)) |sl| return sl.read();
        return .undef;
    }

    pub fn cleanup() void {
        if (emitter_proto) |p| {
            emitter_proto = null;
            p.drop();
        }
    }
};
