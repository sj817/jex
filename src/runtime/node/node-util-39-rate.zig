// Debounce and throttle helpers for node:util.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const EventLoop = _zls.EventLoop;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const PromiseBuiltin = _zls.PromiseBuiltin;
const RtHelpers = _zls.RtHelpers;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end

pub const NodeUtil39Rate = struct {
    fn appendArr(arr: *Collection, item: V) void {
        arr.pushItem(item);
    }

    fn makeArgsArray(args: []const V) V {
        const copy = allocator.alloc(V, args.len) catch @panic("out of memory");

        defer allocator.free(copy);

        for (args, 0..) |v, i| copy[i] = v.read();

        return Collection.make(true, copy);
    }

    fn callFnWithBorrowedArgs(fn_v: V, borrowed: []const V) V {
        const owned = allocator.alloc(V, borrowed.len) catch @panic("out of memory");

        defer allocator.free(owned);

        for (borrowed, 0..) |v, i| owned[i] = v.read();

        return fn_v.asCall().call(owned);
    }

    fn settlePromiseWithCall(fn_v: V, borrowed_args: []const V, p_col: *Collection) void {
        if (comptime !feat.async_rt) unreachable else {
            const res = callFnWithBorrowedArgs(fn_v, borrowed_args);

            if (pending != null) {
                res.drop();
                PromiseBuiltin.rejectPromise(p_col, Flow.caught());
            } else {
                PromiseBuiltin.resolvePromise(p_col, res);
            }
        }
    }

    fn debounceTimerFn(frame: Frame) V {
        if (comptime !feat.async_rt) unreachable else {
            defer Builtins.release(frame.args);
            const st = frame.env[0].asCol();
            st.items[3] = num(0);
            const waiters = st.items[4];
            st.items[4] = Collection.make(true, &.{});

            defer waiters.drop();
            const saved_args = st.items[5];
            st.items[5] = .undef;
            defer saved_args.drop();
            const has_trailing = st.items[6].asBool();
            st.items[6] = boolean(false);
            if (!has_trailing) return .undef;
            const call_slice: []const V =
                if (saved_args.isCol())
                    saved_args.asCol().items
                else
                    &.{};
            const res = callFnWithBorrowedArgs(st.items[0], call_slice);
            if (pending != null) {
                res.drop();
                const err_v = Flow.caught();
                defer err_v.drop();
                for (waiters.asCol().items) |p_v| {
                    PromiseBuiltin.rejectPromise(p_v.asCol(), err_v.read());
                }
                return .undef;
            }
            defer res.drop();
            for (waiters.asCol().items) |p_v| {
                PromiseBuiltin.resolvePromise(p_v.asCol(), res.read());
            }
            return .undef;
        }
    }

    fn debounceCallFn(frame: Frame) V {
        if (comptime !feat.async_rt) unreachable else {
            defer Builtins.release(frame.args);
            const st = frame.env[0].asCol();
            const leading = st.items[2].asBool();
            const active_tid = st.items[3].asNum();
            const p = Collection.makePromise();
            if (leading and active_tid == 0.0) {
                st.items[6] = boolean(false);
                const cb = Callable.make(debounceTimerFn, 0, 0, &.{st.read()});
                st.items[3] = EventLoop.scheduleTimer(&.{ cb, st.items[1].read() }, false);
                settlePromiseWithCall(st.items[0], frame.args, p.asCol());
                return p;
            }
            if (active_tid != 0.0) _ = EventLoop.clearTimer(&.{num(active_tid)});
            st.items[5].replace(makeArgsArray(frame.args));
            st.items[6] = boolean(true);
            appendArr(st.items[4].asCol(), p.read());
            const cb = Callable.make(debounceTimerFn, 0, 0, &.{st.read()});
            st.items[3] = EventLoop.scheduleTimer(&.{ cb, st.items[1].read() }, false);
            return p;
        }
    }

    fn debounce(args: []const V) V {
        if (comptime !feat.async_rt) {
            Builtins.release(args);
            fail("util.debounce requires async runtime");
        } else {
            if (!use_arc) fail("util.debounce requires ARC");
            defer Builtins.release(args);
            const fn_v = Builtins.arg(args, 0);
            if (!fn_v.isCall()) {
                return RtHelpers.throwCodeError(
                    "TypeError",
                    "ERR_INVALID_ARG_TYPE",
                    "The \"fn\" argument must be of type function",
                );
            }
            const delay_v = Builtins.arg(args, 1);
            if (!delay_v.isNum()) {
                return RtHelpers.throwCodeError(
                    "TypeError",
                    "ERR_INVALID_ARG_TYPE",
                    "The \"delay\" argument must be of type number",
                );
            }
            if (!std.math.isFinite(delay_v.asNum()) or delay_v.asNum() < 0.0) {
                return RtHelpers.throwCodeError(
                    "RangeError",
                    "ERR_OUT_OF_RANGE",
                    "The value of \"delay\" is out of range",
                );
            }
            var leading = false;
            const opts_v = Builtins.arg(args, 2);
            if (!opts_v.isUndef() and !opts_v.isNil()) {
                if (!opts_v.isCol() or opts_v.asCol().kind != .object) {
                    return RtHelpers.throwCodeError(
                        "TypeError",
                        "ERR_INVALID_ARG_TYPE",
                        "The \"options\" argument must be of type object",
                    );
                }
                if (opts_v.asCol().lookup("leading")) |slot| {
                    if (!slot.*.isUndef()) {
                        if (!slot.*.isBool()) {
                            return RtHelpers.throwCodeError(
                                "TypeError",
                                "ERR_INVALID_ARG_TYPE",
                                "The \"options.leading\" property must be of type boolean",
                            );
                        }
                        leading = slot.asBool();
                    }
                }
            }
            const st = Collection.make(true, &.{
                fn_v.read(),
                num(delay_v.asNum()),
                boolean(leading),
                num(0),
                Collection.make(true, &.{}),
                .undef,
                boolean(false),
            });
            return Callable.make(debounceCallFn, fn_v.asCall().arity, 0, &.{st});
        }
    }

    fn nowLoopMs() f64 {
        if (comptime !feat.async_rt) unreachable else {
            const diff_ns = EventLoop.monotonicNs() - EventLoop.start_ns;
            const clamped: i128 = if (diff_ns > 0) diff_ns else 0;
            return @as(f64, @floatFromInt(clamped)) / 1_000_000.0;
        }
    }

    fn throttleTickFn(frame: Frame) V {
        if (comptime !feat.async_rt) unreachable else {
            defer Builtins.release(frame.args);
            const st = frame.env[0].asCol();
            st.items[4] = num(0);
            st.items[6] = num(nowLoopMs());
            st.items[3] = num(0);
            const limit: usize = @intFromFloat(st.items[1].asNum());
            const q = st.items[5].asCol();
            const take = @min(limit, q.items.len);
            if (take == 0) return .undef;
            const batch = allocator.alloc(V, take) catch @panic("out of memory");
            defer allocator.free(batch);
            @memcpy(batch, q.items[0..take]);
            const rem = q.items.len - take;
            if (rem > 0) std.mem.copyForwards(V, q.items[0..rem], q.items[take..]);
            q.resizeItems(rem);
            st.items[3] = num(@floatFromInt(take));
            for (batch) |entry_v| {
                defer entry_v.drop();
                const p_col = entry_v.asCol().items[0].asCol();
                const call_args = entry_v.asCol().items[1].asCol().items;
                settlePromiseWithCall(st.items[0], call_args, p_col);
            }
            if (st.items[5].asCol().items.len > 0 and st.items[4].asNum() == 0.0) {
                const cb = Callable.make(throttleTickFn, 0, 0, &.{st.read()});
                st.items[4] = EventLoop.scheduleTimer(&.{ cb, st.items[2].read() }, false);
            }
            return .undef;
        }
    }

    fn throttleCallFn(frame: Frame) V {
        if (comptime !feat.async_rt) unreachable else {
            defer Builtins.release(frame.args);
            const st = frame.env[0].asCol();
            const p = Collection.makePromise();
            const cur_ms = nowLoopMs();
            const interval_ms = st.items[2].asNum();
            if (st.items[4].asNum() == 0.0) {
                if (st.items[6].asNum() < 0.0 or (cur_ms - st.items[6].asNum()) >= interval_ms) {
                    st.items[3] = num(0);
                    st.items[6] = num(cur_ms);
                }
            }
            if (st.items[3].asNum() < st.items[1].asNum() and st.items[5].asCol().items.len == 0) {
                st.items[3] = num(st.items[3].asNum() + 1.0);
                settlePromiseWithCall(st.items[0], frame.args, p.asCol());
                return p;
            }
            const call_ent = Collection.make(true, &.{ p.read(), makeArgsArray(frame.args) });
            appendArr(st.items[5].asCol(), call_ent);
            if (st.items[4].asNum() == 0.0) {
                const elapsed = cur_ms - st.items[6].asNum();
                const rem = interval_ms - elapsed;
                const wait_ms: f64 = if (rem > 1.0) rem else 1.0;
                const cb = Callable.make(throttleTickFn, 0, 0, &.{st.read()});
                st.items[4] = EventLoop.scheduleTimer(&.{ cb, num(wait_ms) }, false);
            }
            return p;
        }
    }

    fn throttle(args: []const V) V {
        if (comptime !feat.async_rt) {
            Builtins.release(args);
            fail("util.throttle requires async runtime");
        } else {
            if (!use_arc) fail("util.throttle requires ARC");
            defer Builtins.release(args);
            const fn_v = Builtins.arg(args, 0);
            if (!fn_v.isCall()) {
                return RtHelpers.throwCodeError(
                    "TypeError",
                    "ERR_INVALID_ARG_TYPE",
                    "The \"fn\" argument must be of type function",
                );
            }
            const limit_v = Builtins.arg(args, 1);
            if (!limit_v.isNum()) {
                return RtHelpers.throwCodeError(
                    "TypeError",
                    "ERR_INVALID_ARG_TYPE",
                    "The \"limit\" argument must be of type number",
                );
            }
            if (!std.math.isFinite(limit_v.asNum()) or
                @trunc(limit_v.asNum()) != limit_v.asNum() or
                limit_v.asNum() < 1.0 or
                limit_v.asNum() > 9_007_199_254_740_991.0)
            {
                return RtHelpers.throwCodeError(
                    "RangeError",
                    "ERR_OUT_OF_RANGE",
                    "The value of \"limit\" is out of range",
                );
            }
            const interval_v = Builtins.arg(args, 2);
            if (!interval_v.isNum()) {
                return RtHelpers.throwCodeError(
                    "TypeError",
                    "ERR_INVALID_ARG_TYPE",
                    "The \"interval\" argument must be of type number",
                );
            }
            if (!std.math.isFinite(interval_v.asNum()) or interval_v.asNum() < 0.0) {
                return RtHelpers.throwCodeError(
                    "RangeError",
                    "ERR_OUT_OF_RANGE",
                    "The value of \"interval\" is out of range",
                );
            }
            const opts_v = Builtins.arg(args, 3);
            if (!opts_v.isUndef() and
                !opts_v.isNil() and
                (!opts_v.isCol() or opts_v.asCol().kind != .object))
            {
                return RtHelpers.throwCodeError(
                    "TypeError",
                    "ERR_INVALID_ARG_TYPE",
                    "The \"options\" argument must be of type object",
                );
            }
            const st = Collection.make(true, &.{
                fn_v.read(),
                num(limit_v.asNum()),
                num(interval_v.asNum()),
                num(0),
                num(0),
                Collection.make(true, &.{}),
                num(-1.0),
            });
            return Callable.make(throttleCallFn, fn_v.asCall().arity, 0, &.{st});
        }
    }
};
