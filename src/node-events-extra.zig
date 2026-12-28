// Native node:events extra helpers: getEventListeners, setMaxListeners, and addAbortListener.
const NodeEventsExtra = struct {
    const eq = std.mem.eql;

    fn getEventListeners(args: []const V) V {
        defer Builtins.release(args);
        const tv = Builtins.arg(args, 0);
        if (tv != .collection or (tv.collection.kind != .event_emitter and tv.collection.kind != .event_target and tv.collection.kind != .abort_signal)) {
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
        switch (tv.collection.kind) {
            .event_emitter => {
                for (tv.collection.event_emitter.?.listeners.items) |item| {
                    if (eq(u8, item.event, ev_name)) {
                        out.append(allocator, item.fn_val.read()) catch @panic("out of memory");
                    }
                }
            },
            .event_target => {
                for (tv.collection.event_target.?.entries.items) |item| {
                    if (eq(u8, item.ev_type, ev_name)) {
                        out.append(allocator, item.listener.read()) catch @panic("out of memory");
                    }
                }
            },
            .abort_signal => {
                for (tv.collection.abort_signal.?.listeners.items) |item| {
                    if (eq(u8, item.ev_type, ev_name)) {
                        out.append(allocator, item.listener.read()) catch @panic("out of memory");
                    }
                }
            },
            else => unreachable,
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
        if (args.len > 1) {
            for (args[1..]) |target| {
                if (target != .collection) {
                    return RtHelpers.throwCodeError(
                        "TypeError",
                        "ERR_INVALID_ARG_TYPE",
                        "The \"eventTarget\" argument must be an instance of EventTarget or EventEmitter",
                    );
                }
                switch (target.collection.kind) {
                    .event_emitter => target.collection.event_emitter.?.max_listeners = max_val,
                    .event_target, .abort_signal => {},
                    else => return RtHelpers.throwCodeError(
                        "TypeError",
                        "ERR_INVALID_ARG_TYPE",
                        "The \"eventTarget\" argument must be an instance of EventTarget or EventEmitter",
                    ),
                }
            }
        }
        return .undef;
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
};
