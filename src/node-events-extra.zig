// Native node:events extra helpers: getEventListeners, setMaxListeners, addAbortListener, and on.
const NodeEventsExtra = struct {
    const eq = std.mem.eql;

    fn getEventListeners(args: []const V) V {
        defer Builtins.release(args);
        const tv = Builtins.arg(args, 0);
        const ee_col = NodeEvents.unwrapEmitterCol(tv);
        const is_target = tv == .collection and (tv.collection.kind == .event_target or tv.collection.kind == .abort_signal);
        if (ee_col == null and !is_target) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"emitter\" argument must be an instance of EventEmitter or EventTarget",
            );
        }
        const ev_name = RtHelpers.toWebString(Builtins.arg(args, 1));
        defer allocator.free(ev_name);
        var out: std.ArrayList(V) = .empty;
        defer out.deinit(allocator);
        if (ee_col) |ec| {
            for (ec.event_emitter.?.listeners.items) |item| {
                if (eq(u8, item.event, ev_name)) {
                    out.append(allocator, item.fn_val.read()) catch @panic("out of memory");
                }
            }
        } else if (tv.collection.kind == .event_target) {
            for (tv.collection.event_target.?.entries.items) |item| {
                if (eq(u8, item.ev_type, ev_name)) {
                    out.append(allocator, item.listener.read()) catch @panic("out of memory");
                }
            }
        } else {
            for (tv.collection.abort_signal.?.listeners.items) |item| {
                if (eq(u8, item.ev_type, ev_name)) {
                    out.append(allocator, item.listener.read()) catch @panic("out of memory");
                }
            }
        }
        return Collection.make(true, out.items);
    }

    fn setMaxListeners(args: []const V) V {
        defer Builtins.release(args);
        var n_val: f64 = 10.0;
        if (args.len > 0 and args[0] != .undef) {
            if (args[0] != .num or std.math.isNan(args[0].num) or args[0].num < 0.0) {
                return RtHelpers.throwCodeError(
                    "RangeError",
                    "ERR_OUT_OF_RANGE",
                    "The value of \"n\" is out of range. It must be a non-negative number.",
                );
            }
            n_val = args[0].num;
        }
        const max_val: usize = if (std.math.isInf(n_val))
            std.math.maxInt(usize)
        else
            @intFromFloat(@trunc(@min(n_val, 9007199254740991.0)));
        if (args.len <= 1) {
            NodeEvents.default_max_listeners = max_val;
            return .undef;
        }
        for (args[1..]) |target| {
            if (NodeEvents.unwrapEmitterCol(target)) |ec| {
                ec.event_emitter.?.max_listeners = max_val;
            } else if (target == .collection and (target.collection.kind == .event_target or target.collection.kind == .abort_signal)) {
                // EventTarget and AbortSignal do not cap listener counts.
            } else {
                return RtHelpers.throwCodeError(
                    "TypeError",
                    "ERR_INVALID_ARG_TYPE",
                    "The \"eventTarget\" argument must be an instance of EventTarget or EventEmitter",
                );
            }
        }
        return .undef;
    }

    fn getDefaultMaxListeners(args: []const V) V {
        defer Builtins.release(args);
        return Builtins.size(NodeEvents.default_max_listeners);
    }

    fn getMaxListeners(args: []const V) V {
        defer Builtins.release(args);
        const tv = Builtins.arg(args, 0);
        if (NodeEvents.unwrapEmitterCol(tv)) |ec| {
            return Builtins.size(ec.event_emitter.?.max_listeners);
        }
        if (tv == .collection and (tv.collection.kind == .event_target or tv.collection.kind == .abort_signal)) {
            return Builtins.size(NodeEvents.default_max_listeners);
        }
        return RtHelpers.throwCodeError(
            "TypeError",
            "ERR_INVALID_ARG_TYPE",
            "The \"emitter\" argument must be an instance of EventEmitter or EventTarget",
        );
    }

    fn listenerCountStatic(args: []const V) V {
        defer Builtins.release(args);
        const ee_col = NodeEvents.unwrapEmitterCol(Builtins.arg(args, 0)) orelse {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"emitter\" argument must be an instance of EventEmitter",
            );
        };
        return NodeEvents.emitterMethod("listenerCount", .{ .collection = ee_col }, args[1..]);
    }

    fn errorMonitor(args: []const V) V {
        defer Builtins.release(args);
        if (comptime feat.symbol) return SymbolRuntime.makeWellKnown(91, "events.errorMonitor");
        return str("events.errorMonitor");
    }

    fn captureRejectionSymbol(args: []const V) V {
        defer Builtins.release(args);
        if (comptime feat.symbol) return SymbolRuntime.forKey(&.{str("nodejs.rejection")});
        return str("nodejs.rejection");
    }

    fn captureRejectionsVal(args: []const V) V {
        defer Builtins.release(args);
        return boolean(false);
    }

    fn disposeAbortThunk(frame: Frame) V {
        defer Builtins.release(frame.args);
        if (frame.env.len < 2) return .undef;
        const sig_v = frame.env[0];
        const cb = frame.env[1];
        if (sig_v == .collection and sig_v.collection.kind == .abort_signal) {
            sig_v.collection.abort_signal.?.removeListener("abort", cb);
        }
        return .undef;
    }

    fn makeDisposable(dispose_fn: V) V {
        if (comptime feat.symbol) {
            const sym = SymbolRuntime.makeWellKnown(SymbolRuntime.DISPOSE_ID, "Symbol.dispose");
            return Collection.make(false, &.{ sym, dispose_fn });
        }
        dispose_fn.drop();
        return Collection.make(false, &.{});
    }

    fn noopDispose(frame: Frame) V {
        defer Builtins.release(frame.args);
        return .undef;
    }

    fn addAbortListener(args: []const V) V {
        if (!use_arc) fail("events.addAbortListener requires ARC");
        defer Builtins.release(args);
        const sig_v = Builtins.arg(args, 0);
        if (sig_v != .collection or sig_v.collection.kind != .abort_signal) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"signal\" argument must be an instance of AbortSignal",
            );
        }
        const cb = Builtins.arg(args, 1);
        if (cb != .callable) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"listener\" argument must be of type function",
            );
        }
        const sig_col = sig_v.collection;
        const sig = sig_col.abort_signal.?;
        if (sig.aborted) {
            const ev_obj = EventObj.create("abort", false, false, false, false, .undef);
            const ev_v = Collection.makeWebEvent(ev_obj);
            defer ev_v.drop();
            ev_obj.target = sig_col.read();
            RtHelpers.scheduleCallback(cb, ev_v);
            return makeDisposable(Callable.make(noopDispose, 0, 0, &.{}));
        }
        sig.addListener(sig_col, "abort", cb, true);
        return makeDisposable(Callable.make(disposeAbortThunk, 0, 0, &.{ sig_v.read(), cb.read() }));
    }

    const OnSignalOpt = union(enum) {
        none,
        signal: *Collection,
        invalid: []const u8,
    };

    fn parseOnSignal(opts: V) OnSignalOpt {
        if (opts == .undef or opts == .nil) return .none;
        if (opts != .collection or opts.collection.kind != .object) {
            return .{ .invalid = "The \"options\" argument must be of type object" };
        }
        const sig_slot = opts.collection.lookup("signal") orelse return .none;
        if (sig_slot.* == .undef or sig_slot.* == .nil) return .none;
        if (sig_slot.* != .collection or sig_slot.collection.kind != .abort_signal) {
            return .{ .invalid = "The \"options.signal\" property must be an instance of AbortSignal" };
        }
        return .{ .signal = sig_slot.collection };
    }

    fn makeAbortErr(reason: V) V {
        const err_v = if (reason != .undef)
            Collection.make(false, &.{
                str("name"),    str("AbortError"),
                str("message"), str("The operation was aborted"),
                str("code"),    str("ABORT_ERR"),
                str("cause"),   reason,
            })
        else
            Collection.make(false, &.{
                str("name"),    str("AbortError"),
                str("message"), str("The operation was aborted"),
                str("code"),    str("ABORT_ERR"),
            });
        err_v.collection.is_error = true;
        return err_v;
    }

    fn selfAsyncIterThunk(frame: Frame) V {
        defer Builtins.release(frame.args);
        return frame.receiver.read();
    }

    fn failOnState(st: *Collection, err: V) void {
        const waiters = st.items[1].collection;
        if (waiters.items.len > 0) {
            const old_waiters = waiters.items;
            waiters.items = &.{};
            for (old_waiters) |w| {
                PromiseBuiltin.rejectPromise(w.collection, err.read());
                w.drop();
            }
            allocator.free(old_waiters);
            err.drop();
            return;
        }
        st.items[3].replace(err);
        st.items[4] = boolean(true);
    }

    fn clearOnQueues(st: *Collection) void {
        if (st.items[4].boolean) {
            st.items[4] = boolean(false);
            st.items[3].replace(.undef);
        }
        const queue = st.items[0].collection;
        if (queue.items.len > 0) {
            const old_q = queue.items;
            queue.items = &.{};
            for (old_q) |item| item.drop();
            allocator.free(old_q);
        }
        const waiters = st.items[1].collection;
        if (waiters.items.len > 0) {
            const old_w = waiters.items;
            waiters.items = &.{};
            for (old_w) |w| {
                PromiseBuiltin.resolvePromise(w.collection, GeneratorOps.makeIterResult(.undef, true));
                w.drop();
            }
            allocator.free(old_w);
        }
    }

    fn onEventThunk(frame: Frame) V {
        const st = frame.env[0].collection;
        if (st.items[2].boolean) {
            Builtins.release(frame.args);
            return .undef;
        }
        const row = Collection.make(true, frame.args);
        const waiters = st.items[1].collection;
        if (waiters.items.len > 0) {
            const p_v = waiters.items[0];
            std.mem.copyForwards(V, waiters.items[0 .. waiters.items.len - 1], waiters.items[1..]);
            waiters.items = allocator.realloc(waiters.items, waiters.items.len - 1) catch @panic("out of memory");
            defer p_v.drop();
            PromiseBuiltin.resolvePromise(p_v.collection, GeneratorOps.makeIterResult(row, false));
            return .undef;
        }
        const queue = st.items[0].collection;
        const len = queue.items.len;
        queue.items = allocator.realloc(queue.items, len + 1) catch @panic("out of memory");
        queue.items[len] = row;
        return .undef;
    }

    fn onErrThunk(frame: Frame) V {
        const st = frame.env[0].collection;
        if (st.items[2].boolean) {
            Builtins.release(frame.args);
            return .undef;
        }
        st.items[2] = boolean(true);
        const err = Builtins.arg(frame.args, 0).read();
        Builtins.release(frame.args);
        failOnState(st, err);
        return .undef;
    }

    fn onAbortThunk(frame: Frame) V {
        defer frame.releaseExtra(1);
        const ev = Builtins.arg(frame.args, 0);
        defer ev.drop();
        const st = frame.env[0].collection;
        if (st.items[2].boolean) return .undef;
        st.items[2] = boolean(true);
        var reason: V = .undef;
        if (ev == .collection and ev.collection.kind == .web_event) {
            const tgt = ev.collection.web_event.?.target;
            if (tgt == .collection and tgt.collection.kind == .abort_signal) {
                reason = tgt.collection.abort_signal.?.reason.read();
            }
        }
        failOnState(st, makeAbortErr(reason));
        return .undef;
    }

    fn onCleanup(env: []const V) void {
        const emitter = env[1];
        const ev_name = env[2].str.bytes;
        const on_ev = env[3];
        const on_err = env[4];
        const sig_v = env[5];
        const on_abort = env[6];
        if (emitter == .collection) {
            switch (emitter.collection.kind) {
                .event_emitter => {
                    const ee = emitter.collection.event_emitter.?;
                    ee.removeListener(ev_name, on_ev);
                    if (on_err == .callable) ee.removeListener("error", on_err);
                },
                .event_target => emitter.collection.event_target.?.removeEntry(ev_name, on_ev),
                .abort_signal => emitter.collection.abort_signal.?.removeListener(ev_name, on_ev),
                else => {},
            }
        }
        if (sig_v == .collection and sig_v.collection.kind == .abort_signal and on_abort == .callable) {
            sig_v.collection.abort_signal.?.removeListener("abort", on_abort);
        }
    }

    fn onNextThunk(frame: Frame) V {
        defer Builtins.release(frame.args);
        const st = frame.env[0].collection;
        const queue = st.items[0].collection;
        if (queue.items.len > 0) {
            const val = queue.items[0];
            std.mem.copyForwards(V, queue.items[0 .. queue.items.len - 1], queue.items[1..]);
            queue.items = allocator.realloc(queue.items, queue.items.len - 1) catch @panic("out of memory");
            return AsyncIterOps.resolvedResult(val, false);
        }
        if (st.items[4].boolean) {
            st.items[4] = boolean(false);
            const err = st.items[3];
            st.items[3] = .undef;
            onCleanup(frame.env);
            return AsyncIterOps.rejectedPromise(err);
        }
        if (st.items[2].boolean) {
            onCleanup(frame.env);
            return AsyncIterOps.resolvedResult(.undef, true);
        }
        const p = Collection.makePromise();
        const waiters = st.items[1].collection;
        const len = waiters.items.len;
        waiters.items = allocator.realloc(waiters.items, len + 1) catch @panic("out of memory");
        waiters.items[len] = p.read();
        return p;
    }

    fn onReturnThunk(frame: Frame) V {
        defer Builtins.release(frame.args);
        const st = frame.env[0].collection;
        st.items[2] = boolean(true);
        onCleanup(frame.env);
        clearOnQueues(st);
        return AsyncIterOps.resolvedResult(Builtins.arg(frame.args, 0).read(), true);
    }

    fn onThrowThunk(frame: Frame) V {
        defer Builtins.release(frame.args);
        const st = frame.env[0].collection;
        st.items[2] = boolean(true);
        onCleanup(frame.env);
        clearOnQueues(st);
        return AsyncIterOps.rejectedPromise(Builtins.arg(frame.args, 0).read());
    }

    fn makeOnMethod(
        func: *const fn (Frame) V,
        arity: usize,
        st: V,
        emitter: V,
        ev_str: V,
        on_event: V,
        on_err: V,
        sig_v: V,
        on_abort: V,
    ) V {
        return Callable.make(func, arity, 0, &.{
            st.read(),
            emitter.read(),
            ev_str.read(),
            on_event.read(),
            on_err.read(),
            sig_v.read(),
            on_abort.read(),
        });
    }

    fn makeOnIterObj(next_fn: V, ret_fn: V, throw_fn: V) V {
        if (comptime feat.symbol) {
            const sym = SymbolRuntime.makeWellKnown(SymbolRuntime.ASYNC_ITERATOR_ID, "Symbol.asyncIterator");
            const self_fn = Callable.make(selfAsyncIterThunk, 0, 0, &.{});
            return Collection.make(false, &.{
                str("next"),   next_fn,
                str("return"), ret_fn,
                str("throw"),  throw_fn,
                sym,           self_fn,
            });
        }
        return Collection.make(false, &.{
            str("next"),   next_fn,
            str("return"), ret_fn,
            str("throw"),  throw_fn,
        });
    }

    fn onAsync(args: []const V) V {
        if (comptime !feat.async_rt) {
            Builtins.release(args);
            fail("events.on requires async runtime");
        } else {
            if (!use_arc) fail("EventEmitter requires ARC");
            defer Builtins.release(args);
            const tv = Builtins.arg(args, 0);
            const ee_col = NodeEvents.unwrapEmitterCol(tv);
            const is_target = tv == .collection and (tv.collection.kind == .event_target or tv.collection.kind == .abort_signal);
            if (ee_col == null and !is_target) {
                return RtHelpers.throwCodeError(
                    "TypeError",
                    "ERR_INVALID_ARG_TYPE",
                    "The \"emitter\" argument must be an instance of EventEmitter or EventTarget",
                );
            }
            var sig_col: ?*Collection = null;
            switch (parseOnSignal(Builtins.arg(args, 2))) {
                .none => {},
                .signal => |sc| {
                    if (sc.abort_signal.?.aborted) {
                        pending = makeAbortErr(sc.abort_signal.?.reason.read());
                        return .undef;
                    }
                    sig_col = sc;
                },
                .invalid => |msg| return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", msg),
            }
            const ev_name = RtHelpers.toWebString(Builtins.arg(args, 1));
            defer allocator.free(ev_name);
            const st = Collection.make(true, &.{
                Collection.make(true, &.{}),
                Collection.make(true, &.{}),
                boolean(false),
                .undef,
                boolean(false),
            });
            defer st.drop();
            const ev_str = RtHelpers.makeStr(ev_name);
            defer ev_str.drop();
            const on_event = Callable.make(onEventThunk, 0, 0, &.{st.read()});
            defer on_event.drop();
            var on_err: V = .undef;
            defer on_err.drop();
            var on_abort: V = .undef;
            defer on_abort.drop();
            const target_col = ee_col orelse tv.collection;
            switch (target_col.kind) {
                .event_emitter => {
                    const ee = target_col.event_emitter.?;
                    if (eq(u8, ev_name, "error")) {
                        ee.addListener(target_col, ev_name, on_event, false, false, 0);
                    } else {
                        const pid = NodeEvents.next_pair_id;
                        NodeEvents.next_pair_id += 1;
                        on_err = Callable.make(onErrThunk, 1, 0, &.{st.read()});
                        ee.addListener(target_col, ev_name, on_event, false, false, pid);
                        ee.addListener(target_col, "error", on_err, true, false, pid);
                    }
                },
                .event_target => target_col.event_target.?.addEntry(target_col, ev_name, on_event, false),
                .abort_signal => target_col.abort_signal.?.addListener(target_col, ev_name, on_event, false),
                else => unreachable,
            }
            if (sig_col) |sc| {
                on_abort = Callable.make(onAbortThunk, 1, 0, &.{st.read()});
                sc.abort_signal.?.addListener(sc, "abort", on_abort, true);
            }
            const target_v: V = .{ .collection = target_col };
            const sig_v: V = if (sig_col) |sc| .{ .collection = sc } else .undef;
            const next_fn = makeOnMethod(onNextThunk, 0, st, target_v, ev_str, on_event, on_err, sig_v, on_abort);
            const ret_fn = makeOnMethod(onReturnThunk, 1, st, target_v, ev_str, on_event, on_err, sig_v, on_abort);
            const throw_fn = makeOnMethod(onThrowThunk, 1, st, target_v, ev_str, on_event, on_err, sig_v, on_abort);
            return makeOnIterObj(next_fn, ret_fn, throw_fn);
        }
    }

    var emitter_proto: ?*Collection = null;

    fn attachEmitterOn(obj: *Collection) *Collection {
        if (obj.lookup("\x00ee")) |sl| {
            if (sl.* == .collection and sl.collection.kind == .event_emitter) return sl.collection;
        }
        if (!use_arc) fail("EventEmitter requires ARC");
        const ee = EventEmitterObj.create();
        ee.max_listeners = NodeEvents.default_max_listeners;
        const ee_v = Collection.makeEventEmitter(ee);
        CallableProps.appendRaw(obj, str("\x00ee"), ee_v);
        return ee_v.collection;
    }

    fn ensureEmitterCol(v: V) ?*Collection {
        if (v == .collection) {
            if (v.collection.kind == .event_emitter) return v.collection;
            if (v.collection.kind == .object) return attachEmitterOn(v.collection);
            return null;
        }
        if (v == .callable) return attachEmitterOn(CallableProps.ensureProps(v.callable));
        return null;
    }

    fn makeProtoMethod(comptime name: []const u8, arity: usize) V {
        const S = struct {
            fn run(frame: Frame) V {
                defer Builtins.release(frame.args);
                const ee_col = ensureEmitterCol(frame.receiver) orelse
                    return Flow.throwError("TypeError", "EventEmitter method called on incompatible receiver");
                return NodeEvents.emitterSubMethod(name, frame.receiver, .{ .collection = ee_col }, frame.args);
            }
        };
        return .{ .callable = .{ .code = S.run, .arity = arity, .named = 0, .env = null } };
    }

    fn ensureEmitterProto() *Collection {
        if (emitter_proto) |p| return p;
        const col = Collection.make(false, &.{}).collection;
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

    fn emitterProto(args: []const V) V {
        defer Builtins.release(args);
        return (V{ .collection = ensureEmitterProto() }).read();
    }

    fn lookupProtoMethod(name: []const u8) V {
        const col = ensureEmitterProto();
        if (col.lookup(name)) |sl| return sl.read();
        return .undef;
    }

    fn cleanup() void {
        if (emitter_proto) |p| {
            emitter_proto = null;
            p.drop();
        }
    }
};
