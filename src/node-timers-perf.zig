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
        const err_v = reason_v orelse RtHelpers.makeDomError("AbortError", "This operation was aborted", 20);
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
    fn schedulerWait(args: []const V) V {
        if (!use_arc) fail("timers require ARC");
        defer Builtins.release(args);
        return schedulePromise(Builtins.arg(args, 0), .undef, Builtins.arg(args, 1), false);
    }
    fn schedulerYield(args: []const V) V {
        if (!use_arc) fail("timers require ARC");
        defer Builtins.release(args);
        return schedulePromise(.undef, .undef, .undef, true);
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

    fn makeAsyncIterObj(next_fn: V, return_fn: V) V {
        if (comptime feat.symbol) {
            const sym = SymbolRuntime.makeWellKnown(SymbolRuntime.ASYNC_ITERATOR_ID, "Symbol.asyncIterator");
            const self_fn = Callable.make(selfAsyncIterThunk, 0, 0, &.{});
            return Collection.make(false, &.{
                str("next"),   next_fn,
                str("return"), return_fn,
                sym,           self_fn,
            });
        }
        return Collection.make(false, &.{
            str("next"),   next_fn,
            str("return"), return_fn,
        });
    }

    fn intervalOnTick(frame: Frame) V {
        defer Builtins.release(frame.args);
        const st = frame.env[0].collection;
        if (st.items[2].boolean) return .undef;
        const waiters = st.items[1].collection;
        if (waiters.items.len > 0) {
            const p_v = waiters.items[0];
            std.mem.copyForwards(V, waiters.items[0 .. waiters.items.len - 1], waiters.items[1..]);
            waiters.items = allocator.realloc(waiters.items, waiters.items.len - 1) catch @panic("out of memory");
            defer p_v.drop();
            PromiseBuiltin.resolvePromise(p_v.collection, GeneratorOps.makeIterResult(frame.env[1].read(), false));
            return .undef;
        }
        st.items[0] = num(st.items[0].num + 1);
        return .undef;
    }

    fn intervalOnAbort(frame: Frame) V {
        defer frame.releaseExtra(1);
        const ev = Builtins.arg(frame.args, 0);
        defer ev.drop();
        const st = frame.env[0].collection;
        if (st.items[2].boolean) return .undef;
        st.items[2] = boolean(true);
        st.items[0] = num(0);
        _ = EventLoop.clearTimer(&.{st.items[5]});
        var reason: V = .undef;
        if (ev == .collection and ev.collection.kind == .web_event) {
            const tgt = ev.collection.web_event.?.target;
            if (tgt == .collection and tgt.collection.kind == .abort_signal) {
                reason = tgt.collection.abort_signal.?.reason.read();
            }
        }
        const err = makeAbortErr(reason);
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
            return .undef;
        }
        st.items[3].replace(err);
        st.items[4] = boolean(true);
        return .undef;
    }

    fn intervalNext(frame: Frame) V {
        defer Builtins.release(frame.args);
        const st = frame.env[0].collection;
        if (st.items[4].boolean) {
            st.items[4] = boolean(false);
            const err = st.items[3];
            st.items[3] = .undef;
            return AsyncIterOps.rejectedPromise(err);
        }
        if (st.items[0].num > 0) {
            st.items[0] = num(st.items[0].num - 1);
            return AsyncIterOps.resolvedResult(frame.env[1].read(), false);
        }
        if (st.items[2].boolean) return AsyncIterOps.resolvedResult(.undef, true);
        const p = Collection.makePromise();
        const waiters = st.items[1].collection;
        const len = waiters.items.len;
        waiters.items = allocator.realloc(waiters.items, len + 1) catch @panic("out of memory");
        waiters.items[len] = p.read();
        return p;
    }

    fn intervalReturn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const st = frame.env[0].collection;
        if (!st.items[2].boolean) {
            st.items[2] = boolean(true);
            st.items[0] = num(0);
            _ = EventLoop.clearTimer(&.{st.items[5]});
            if (frame.env[1] == .collection and frame.env[1].collection.kind == .abort_signal) {
                frame.env[1].collection.abort_signal.?.removeListener("abort", frame.env[2]);
            }
            const waiters = st.items[1].collection;
            if (waiters.items.len > 0) {
                const old_waiters = waiters.items;
                waiters.items = &.{};
                for (old_waiters) |w| {
                    PromiseBuiltin.resolvePromise(w.collection, GeneratorOps.makeIterResult(.undef, true));
                    w.drop();
                }
                allocator.free(old_waiters);
            }
        }
        if (st.items[4].boolean) {
            st.items[4] = boolean(false);
            st.items[3].replace(.undef);
        }
        return AsyncIterOps.resolvedResult(Builtins.arg(frame.args, 0).read(), true);
    }

    fn setIntervalPromise(args: []const V) V {
        if (!use_arc) fail("timers require ARC");
        defer Builtins.release(args);
        const delay_v = Builtins.arg(args, 0);
        if (delay_v == .callable or (delay_v == .collection and delay_v.collection.kind != .date)) {
            pending = makeTypeCodeError("The \"delay\" argument must be of type number");
            return .undef;
        }
        const value_v = Builtins.arg(args, 1);
        var sig_col: ?*Collection = null;
        switch (parseSignalOption(Builtins.arg(args, 2))) {
            .none => {},
            .signal => |sc| sig_col = sc,
            .aborted => |reason| {
                const st = Collection.make(true, &.{ num(0), Collection.make(true, &.{}), boolean(true), makeAbortErr(reason), boolean(true), num(0) });
                defer st.drop();
                const next_fn = Callable.make(intervalNext, 0, 0, &.{ st.read(), .undef });
                const ret_fn = Callable.make(intervalReturn, 1, 0, &.{ st.read(), .undef, .undef });
                return makeAsyncIterObj(next_fn, ret_fn);
            },
            .invalid => |msg| {
                pending = makeTypeCodeError(msg);
                return .undef;
            },
        }
        const st = Collection.make(true, &.{ num(0), Collection.make(true, &.{}), boolean(false), .undef, boolean(false), num(0) });
        defer st.drop();
        var on_abort_opt: ?V = null;
        defer if (on_abort_opt) |oa| oa.drop();
        if (sig_col) |sc| {
            const on_abort = Callable.make(intervalOnAbort, 1, 0, &.{st.read()});
            on_abort_opt = on_abort;
            sc.abort_signal.?.addListener(sc, "abort", on_abort, true);
        }
        const on_tick = Callable.make(intervalOnTick, 0, 0, &.{ st.read(), value_v.read() });
        const delay_arg = if (delay_v == .undef) num(1) else delay_v.read();
        const tid = EventLoop.scheduleTimer(&.{ on_tick, delay_arg }, true);
        st.collection.items[5] = tid;
        const next_fn = Callable.make(intervalNext, 0, 0, &.{ st.read(), value_v.read() });
        const ret_fn = Callable.make(intervalReturn, 1, 0, &.{
            st.read(),
            if (sig_col) |sc| sc.read() else .undef,
            if (on_abort_opt) |oa| oa.read() else .undef,
        });
        return makeAsyncIterObj(next_fn, ret_fn);
    }
};
