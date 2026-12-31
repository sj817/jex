// Native node:perf_hooks (performance.timeOrigin), Timeout/Immediate handles, and node:timers/promises runtime.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const AsyncIterOps = _zls.AsyncIterOps;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const EventLoop = _zls.EventLoop;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const GeneratorOps = _zls.GeneratorOps;
const NumberBuiltin = _zls.NumberBuiltin;
const PromiseBuiltin = _zls.PromiseBuiltin;
const RtHelpers = _zls.RtHelpers;
const SymbolRuntime = _zls.SymbolRuntime;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var global_io: std.Io = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const PerfHooks = struct {
    var time_origin_ms: f64 = 0;

    fn init() void {
        const now_ns = std.Io.Clock.real.now(global_io).nanoseconds;
        time_origin_ms = @as(f64, @floatFromInt(now_ns)) / 1_000_000.0;
    }
    fn timeOrigin() V {
        return num(time_origin_ms);
    }
};

pub const TimerHandles = struct {
    const HandleRef = struct { col: *Collection, id: u64 };

    fn cleanup() void {}

    fn getToPrimSym() V {
        return SymbolRuntime.makeWellKnown(SymbolRuntime.TO_PRIMITIVE_ID, "Symbol.toPrimitive");
    }

    fn getDisposeSym() V {
        return SymbolRuntime.makeWellKnown(SymbolRuntime.DISPOSE_ID, "Symbol.dispose");
    }

    fn statelessFn(comptime code: *const fn (Frame) V, comptime arity: u16) V {
        return .{ .callable = .{ .code = code, .arity = arity, .named = 0, .env = null } };
    }

    fn extractHandleId(raw: V, comptime hidden_key: []const u8) ?u64 {
        if (raw == .num) {
            if (!std.math.isFinite(raw.num) or raw.num < 1.0) return null;
            return @intFromFloat(@trunc(raw.num));
        }
        if (raw == .collection and raw.collection.kind == .object) {
            if (raw.collection.lookup(hidden_key)) |slot| {
                if (slot.* == .num and std.math.isFinite(slot.num) and slot.num >= 1.0) {
                    return @intFromFloat(@trunc(slot.num));
                }
            }
            return null;
        }
        if (raw == .str) {
            const n = NumberBuiltin.stringToNumber(raw.str.bytes);
            if (!std.math.isFinite(n) or n < 1.0) return null;
            return @intFromFloat(@trunc(n));
        }
        return null;
    }

    fn requireHandle(frame: Frame, comptime id_key: []const u8) ?HandleRef {
        if (frame.receiver != .collection or frame.receiver.collection.kind != .object) {
            _ = Flow.throwError("TypeError", "Illegal invocation");
            return null;
        }
        const col = frame.receiver.collection;
        const id_slot = col.lookup(id_key) orelse {
            _ = Flow.throwError("TypeError", "Illegal invocation");
            return null;
        };
        if (id_slot.* != .num or !std.math.isFinite(id_slot.num) or id_slot.num < 1.0) {
            _ = Flow.throwError("TypeError", "Illegal invocation");
            return null;
        }
        return .{ .col = col, .id = @intFromFloat(@trunc(id_slot.num)) };
    }

    fn setRefSlot(col: *Collection, refed: bool) void {
        if (col.lookup("\x00refed")) |slot| slot.* = boolean(refed);
    }

    fn getRefSlot(col: *Collection) bool {
        if (col.lookup("\x00refed")) |slot| return slot.* == .boolean and slot.boolean;
        return false;
    }

    fn timeoutRefFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const h = requireHandle(frame, "\x00timer_id") orelse return .undef;
        setRefSlot(h.col, true);
        EventLoop.setTimerRef(h.id, true);
        return frame.receiver.read();
    }

    fn timeoutUnrefFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const h = requireHandle(frame, "\x00timer_id") orelse return .undef;
        setRefSlot(h.col, false);
        EventLoop.setTimerRef(h.id, false);
        return frame.receiver.read();
    }

    fn timeoutHasRefFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const h = requireHandle(frame, "\x00timer_id") orelse return .undef;
        return boolean(getRefSlot(h.col));
    }

    fn timeoutRefreshFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const h = requireHandle(frame, "\x00timer_id") orelse return .undef;
        EventLoop.refreshTimer(h.id, getRefSlot(h.col));
        return frame.receiver.read();
    }

    fn timeoutToPrimitiveFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const h = requireHandle(frame, "\x00timer_id") orelse return .undef;
        return num(@floatFromInt(h.id));
    }

    fn timeoutDisposeFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const h = requireHandle(frame, "\x00timer_id") orelse return .undef;
        EventLoop.clearTimerById(h.id);
        return .undef;
    }

    fn immediateRefFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const h = requireHandle(frame, "\x00imm_id") orelse return .undef;
        setRefSlot(h.col, true);
        EventLoop.setImmediateRef(h.id, true);
        return frame.receiver.read();
    }

    fn immediateUnrefFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const h = requireHandle(frame, "\x00imm_id") orelse return .undef;
        setRefSlot(h.col, false);
        EventLoop.setImmediateRef(h.id, false);
        return frame.receiver.read();
    }

    fn immediateHasRefFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const h = requireHandle(frame, "\x00imm_id") orelse return .undef;
        return boolean(getRefSlot(h.col));
    }

    fn immediateDisposeFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const h = requireHandle(frame, "\x00imm_id") orelse return .undef;
        EventLoop.clearImmediateById(h.id);
        return .undef;
    }

    fn makeTimeoutObj(id: u64) V {
        const id_v = num(@floatFromInt(id));
        if (comptime feat.symbol) {
            return Collection.make(false, &.{
                str("\x00tag"),      str("Timeout"),
                str("\x00timer_id"), id_v,
                str("\x00refed"),    boolean(true),
                str("ref"),          statelessFn(timeoutRefFn, 0),
                str("unref"),        statelessFn(timeoutUnrefFn, 0),
                str("hasRef"),       statelessFn(timeoutHasRefFn, 0),
                str("refresh"),      statelessFn(timeoutRefreshFn, 0),
                getToPrimSym(),      statelessFn(timeoutToPrimitiveFn, 1),
                getDisposeSym(),     statelessFn(timeoutDisposeFn, 0),
            });
        }
        return Collection.make(false, &.{
            str("\x00tag"),      str("Timeout"),
            str("\x00timer_id"), id_v,
            str("\x00refed"),    boolean(true),
            str("ref"),          statelessFn(timeoutRefFn, 0),
            str("unref"),        statelessFn(timeoutUnrefFn, 0),
            str("hasRef"),       statelessFn(timeoutHasRefFn, 0),
            str("refresh"),      statelessFn(timeoutRefreshFn, 0),
        });
    }

    fn makeImmediateObj(id: u64) V {
        const id_v = num(@floatFromInt(id));
        if (comptime feat.symbol) {
            return Collection.make(false, &.{
                str("\x00tag"),    str("Immediate"),
                str("\x00imm_id"), id_v,
                str("\x00refed"),  boolean(true),
                str("ref"),        statelessFn(immediateRefFn, 0),
                str("unref"),      statelessFn(immediateUnrefFn, 0),
                str("hasRef"),     statelessFn(immediateHasRefFn, 0),
                getDisposeSym(),   statelessFn(immediateDisposeFn, 0),
            });
        }
        return Collection.make(false, &.{
            str("\x00tag"),    str("Immediate"),
            str("\x00imm_id"), id_v,
            str("\x00refed"),  boolean(true),
            str("ref"),        statelessFn(immediateRefFn, 0),
            str("unref"),      statelessFn(immediateUnrefFn, 0),
            str("hasRef"),     statelessFn(immediateHasRefFn, 0),
        });
    }
};

pub const TimersPromises = struct {
    const ParsedOpts = union(enum) {
        ok: struct { signal: ?*Collection, refed: bool },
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
    fn parseOptions(opts: V) ParsedOpts {
        if (opts == .undef or opts == .nil) return .{ .ok = .{ .signal = null, .refed = true } };
        if (opts != .collection or opts.collection.kind != .object) {
            return .{ .invalid = "The \"options\" argument must be of type object" };
        }
        var refed = true;
        if (opts.collection.lookup("ref")) |ref_slot| {
            if (ref_slot.* != .undef) {
                if (ref_slot.* != .boolean) {
                    return .{ .invalid = "The \"options.ref\" property must be of type boolean" };
                }
                refed = ref_slot.boolean;
            }
        }
        var sig_col: ?*Collection = null;
        if (opts.collection.lookup("signal")) |sig_slot| {
            if (sig_slot.* != .undef and sig_slot.* != .nil) {
                if (sig_slot.* != .collection or sig_slot.collection.kind != .abort_signal) {
                    return .{ .invalid = "The \"options.signal\" property must be an instance of AbortSignal" };
                }
                const sig = sig_slot.collection.data.abort_signal.?;
                if (sig.aborted) return .{ .aborted = sig.reason.read() };
                sig_col = sig_slot.collection;
            }
        }
        return .{ .ok = .{ .signal = sig_col, .refed = refed } };
    }
    fn onFireFn(frame: Frame) V {
        defer frame.releaseExtra(0);
        const state = frame.env[2].collection;
        if (state.items[0].boolean) return .undef;
        state.items[0] = boolean(true);
        if (frame.env[3] == .collection) {
            frame.env[3].collection.data.abort_signal.?.removeListener("abort", frame.env[4]);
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
        const tid: u64 = @intFromFloat(state.items[1].num);
        if (tid != 0) {
            if (frame.env[2].boolean) EventLoop.clearImmediateById(tid) else EventLoop.clearTimerById(tid);
        }
        var reason_v: ?V = null;
        if (ev == .collection and ev.collection.kind == .web_event) {
            const tgt = ev.collection.data.web_event.?.target;
            if (tgt == .collection and tgt.collection.kind == .abort_signal) {
                reason_v = tgt.collection.data.abort_signal.?.reason.read();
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
        var refed = true;
        switch (parseOptions(opts_v)) {
            .ok => |o| {
                sig_col = o.signal;
                refed = o.refed;
            },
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
            sc.data.abort_signal.?.addListener(sc, "abort", on_abort, true);
        }
        const on_fire = Callable.make(onFireFn, 0, 0, &.{
            p.read(),
            value_v.read(),
            state.read(),
            if (sig_col) |sc| sc.read() else .undef,
            if (on_abort_opt) |oa| oa.read() else .undef,
        });
        const tid = if (is_immediate)
            EventLoop.scheduleImmediateRaw(&.{on_fire}, refed) orelse 0
        else
            EventLoop.scheduleTimerRaw(&.{ on_fire, delay_v.read() }, false, refed, false) orelse 0;
        state.collection.items[1] = num(@floatFromInt(tid));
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
            const self_fn = TimerHandles.statelessFn(selfAsyncIterThunk, 0);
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
            waiters.resizeItems(waiters.items.len - 1);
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
        const tid: u64 = @intFromFloat(st.items[5].num);
        if (tid != 0) EventLoop.clearTimerById(tid);
        var reason: V = .undef;
        if (ev == .collection and ev.collection.kind == .web_event) {
            const tgt = ev.collection.data.web_event.?.target;
            if (tgt == .collection and tgt.collection.kind == .abort_signal) {
                reason = tgt.collection.data.abort_signal.?.reason.read();
            }
        }
        const err = makeAbortErr(reason);
        const waiters = st.items[1].collection;
        if (waiters.items.len > 0) {
            const old_waiters = waiters.takeItems();
            defer allocator.free(old_waiters);
            for (old_waiters) |w| {
                PromiseBuiltin.rejectPromise(w.collection, err.read());
                w.drop();
            }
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
        st.items[1].collection.pushItem(p.read());
        return p;
    }

    fn intervalReturn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const st = frame.env[0].collection;
        if (!st.items[2].boolean) {
            st.items[2] = boolean(true);
            st.items[0] = num(0);
            const tid: u64 = @intFromFloat(st.items[5].num);
            if (tid != 0) EventLoop.clearTimerById(tid);
            if (frame.env[1] == .collection and frame.env[1].collection.kind == .abort_signal) {
                frame.env[1].collection.data.abort_signal.?.removeListener("abort", frame.env[2]);
            }
            const waiters = st.items[1].collection;
            if (waiters.items.len > 0) {
                const old_waiters = waiters.takeItems();
                defer allocator.free(old_waiters);
                for (old_waiters) |w| {
                    PromiseBuiltin.resolvePromise(w.collection, GeneratorOps.makeIterResult(.undef, true));
                    w.drop();
                }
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
        var refed = true;
        switch (parseOptions(Builtins.arg(args, 2))) {
            .ok => |o| {
                sig_col = o.signal;
                refed = o.refed;
            },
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
            sc.data.abort_signal.?.addListener(sc, "abort", on_abort, true);
        }
        const on_tick = Callable.make(intervalOnTick, 0, 0, &.{ st.read(), value_v.read() });
        const delay_arg = if (delay_v == .undef) num(1) else delay_v.read();
        const tid = EventLoop.scheduleTimerRaw(&.{ on_tick, delay_arg }, true, refed, false) orelse 0;
        st.collection.items[5] = num(@floatFromInt(tid));
        const next_fn = Callable.make(intervalNext, 0, 0, &.{ st.read(), value_v.read() });
        const ret_fn = Callable.make(intervalReturn, 1, 0, &.{
            st.read(),
            if (sig_col) |sc| sc.read() else .undef,
            if (on_abort_opt) |oa| oa.read() else .undef,
        });
        return makeAsyncIterObj(next_fn, ret_fn);
    }
};
