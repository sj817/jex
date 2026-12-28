// Native node:perf_hooks (performance.timeOrigin) and node:timers/promises runtime.
const PerfHooks = struct {
    var time_origin_ms: f64 = 0;

    fn init() void {
        const now_ns = std.Io.Clock.real.now(global_io).nanoseconds;
        time_origin_ms = @as(f64, @floatFromInt(now_ns)) / 1_000_000.0;
    }
    fn timeOrigin() V {
        return num(time_origin_ms);
    }
};

const TimersPromises = struct {
    const SignalResult = union(enum) {
        none,
        signal: *Collection,
        aborted: V,
        invalid: []const u8,
    };

    fn makeTypeCodeError(msg: []const u8) V {
        const err_v = Collection.make(false, &.{
            str("name"),    str("TypeError"),
            str("message"), str(msg),
            str("code"),    str("ERR_INVALID_ARG_TYPE"),
        });
        err_v.collection.is_error = true;
        return err_v;
    }
    fn parseSignalOption(opts: V) SignalResult {
        if (opts == .undef or opts == .nil) return .none;
        if (opts != .collection or opts.collection.kind != .object) {
            return .{ .invalid = "The \"options\" argument must be of type object" };
        }
        const sig_slot = opts.collection.lookup("signal") orelse return .none;
        if (sig_slot.* == .undef or sig_slot.* == .nil) return .none;
        if (sig_slot.* != .collection or sig_slot.collection.kind != .abort_signal) {
            return .{ .invalid = "The \"options.signal\" property must be an instance of AbortSignal" };
        }
        const sig = sig_slot.collection.abort_signal.?;
        if (sig.aborted) return .{ .aborted = sig.reason.read() };
        return .{ .signal = sig_slot.collection };
    }
    fn onFireFn(frame: Frame) V {
        defer frame.releaseExtra(0);
        const state = frame.env[2].collection;
        if (state.items[0].boolean) return .undef;
        state.items[0] = boolean(true);
        if (frame.env[3] == .collection) {
            frame.env[3].collection.abort_signal.?.removeListener("abort", frame.env[4]);
        }
        PromiseBuiltin.resolvePromise(frame.env[0].collection, frame.env[1].read());
        return .undef;
    }
    fn onAbortFn(frame: Frame) V {
        defer frame.releaseExtra(1);
        const ev = Builtins.arg(frame.args, 0);
        defer ev.drop();
        const state = frame.env[1].collection;
        if (state.items[0].boolean) return .undef;
        state.items[0] = boolean(true);
        const tid = state.items[1];
        if (frame.env[2].boolean) {
            _ = EventLoop.clearImmediate(&.{tid});
        } else {
            _ = EventLoop.clearTimer(&.{tid});
        }
        var reason_v: ?V = null;
        if (ev == .collection and ev.collection.kind == .web_event) {
            const tgt = ev.collection.web_event.?.target;
            if (tgt == .collection and tgt.collection.kind == .abort_signal) {
                reason_v = tgt.collection.abort_signal.?.reason.read();
            }
        }
        const err_v = reason_v orelse AbortBuiltin.makeDomError("AbortError", "This operation was aborted", 20);
        PromiseBuiltin.rejectPromise(frame.env[0].collection, err_v);
        return .undef;
    }
    fn schedulePromise(delay_v: V, value_v: V, opts_v: V, is_immediate: bool) V {
        const p = Collection.makePromise();
        if (!is_immediate and (delay_v == .callable or (delay_v == .collection and delay_v.collection.kind != .date))) {
            PromiseBuiltin.rejectPromise(p.collection, makeTypeCodeError("The \"delay\" argument must be of type number"));
            return p;
        }
        var sig_col: ?*Collection = null;
        switch (parseSignalOption(opts_v)) {
            .none => {},
            .signal => |sc| sig_col = sc,
            .aborted => |reason| {
                PromiseBuiltin.rejectPromise(p.collection, reason);
                return p;
            },
            .invalid => |msg| {
                PromiseBuiltin.rejectPromise(p.collection, makeTypeCodeError(msg));
                return p;
            },
        }
        const state = Collection.make(true, &.{ boolean(false), num(0) });
        defer state.drop();
        var on_abort_opt: ?V = null;
        defer if (on_abort_opt) |oa| oa.drop();
        if (sig_col) |sc| {
            const on_abort = Callable.make(onAbortFn, 1, 0, &.{ p.read(), state.read(), boolean(is_immediate) });
            on_abort_opt = on_abort;
            sc.abort_signal.?.addListener(sc, "abort", on_abort, true);
        }
        const on_fire = Callable.make(onFireFn, 0, 0, &.{
            p.read(),
            value_v.read(),
            state.read(),
            if (sig_col) |sc| sc.read() else .undef,
            if (on_abort_opt) |oa| oa.read() else .undef,
        });
        const tid = if (is_immediate)
            EventLoop.scheduleImmediate(&.{on_fire})
        else
            EventLoop.scheduleTimer(&.{ on_fire, delay_v.read() }, false);
        state.collection.items[1] = tid;
        return p;
    }
    fn setTimeoutPromise(args: []const V) V {
        if (!use_arc) fail("timers require ARC");
        defer Builtins.release(args);
        return schedulePromise(Builtins.arg(args, 0), Builtins.arg(args, 1), Builtins.arg(args, 2), false);
    }
    fn setImmediatePromise(args: []const V) V {
        if (!use_arc) fail("timers require ARC");
        defer Builtins.release(args);
        return schedulePromise(.undef, Builtins.arg(args, 0), Builtins.arg(args, 1), true);
    }
};
