// Array.fromAsync state machine and helpers.
// @jex-rt:begin
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const AsyncIterOps = _zls.AsyncIterOps;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const Iterator = _zls.Iterator;
const NumberBuiltin = _zls.NumberBuiltin;
const Pack = _zls.Pack;
const PromiseBuiltin = _zls.PromiseBuiltin;
const SymbolRuntime = _zls.SymbolRuntime;
const V = _zls.V;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var pending: ?V = null;
// @jex-zls:end
pub const AsyncIterFrom = struct {
    fn clearFromAsyncState(st: *Collection) void {
        for (st.items) |*slot| slot.replace(.undef);
    }

    fn finishRejectThunk(frame: Frame) V {
        defer Builtins.release(frame.args);
        PromiseBuiltin.rejectPromise(frame.env[0].asCol(), frame.env[1].read());
        return .undef;
    }

    fn rejectFromAsync(st: *Collection, err: V, close_iter: bool) V {
        const iter_v = st.items[0];
        const out_p = st.items[5];
        st.items[0] = .undef;
        st.items[5] = .undef;
        clearFromAsyncState(st);
        defer iter_v.drop();
        defer out_p.drop();
        if (close_iter and !iter_v.isUndef()) {
            const close_p = AsyncIterOps.callMethod(iter_v, 1, .undef);
            defer close_p.drop();
            const on_ok = Callable.make(finishRejectThunk, 1, 0, &.{ out_p.read(), err.read() });
            const on_err = Callable.make(finishRejectThunk, 1, 0, &.{ out_p.read(), err });
            PromiseBuiltin.attachReaction(close_p.asCol(), .{ .on_fulfilled = on_ok, .on_rejected = on_err });
            return .undef;
        }

        PromiseBuiltin.rejectPromise(out_p.asCol(), err);
        return .undef;
    }

    fn resolveFromAsync(st: *Collection) V {
        const out_arr = st.items[1];
        const out_p = st.items[5];
        st.items[1] = .undef;
        st.items[5] = .undef;
        clearFromAsyncState(st);
        defer out_p.drop();
        PromiseBuiltin.resolvePromise(out_p.asCol(), out_arr);
        return .undef;
    }

    fn pushFromAsyncOut(out_arr: *Collection, val: V) void {
        out_arr.pushItem(val);
    }

    fn fromAsyncMapOk(frame: Frame) V {
        defer frame.releaseExtra(1);
        const mv = Builtins.arg(frame.args, 0);
        const st = frame.env[0].asCol();
        if (st.items[5].isUndef()) {
            mv.drop();
            return .undef;
        }

        pushFromAsyncOut(st.items[1].asCol(), mv);
        pumpFromAsync(st);
        return .undef;
    }

    fn fromAsyncMapErr(frame: Frame) V {
        defer frame.releaseExtra(1);
        const err = Builtins.arg(frame.args, 0);
        const st = frame.env[0].asCol();
        if (st.items[5].isUndef()) {
            err.drop();
            return .undef;
        }

        return rejectFromAsync(st, err, true);
    }

    fn fromAsyncStepOk(frame: Frame) V {
        defer frame.releaseExtra(1);
        const res = Builtins.arg(frame.args, 0);
        defer res.drop();
        const st = frame.env[0].asCol();
        if (st.items[5].isUndef()) return .undef;
        if (!res.isCol() or res.asCol().kind != .object) {
            const err = Flow.makeNamedError("TypeError", str("Iterator result is not an object"));
            return rejectFromAsync(st, err, false);
        }

        const done_v = Collection.getBorrowed(res, str("done"));
        if (pending != null) {
            done_v.drop();
            return rejectFromAsync(st, Flow.caught(), false);
        }

        if (done_v.truth()) return resolveFromAsync(st);
        const val = Collection.getBorrowed(res, str("value"));
        if (pending != null) {
            val.drop();
            return rejectFromAsync(st, Flow.caught(), false);
        }

        const idx = st.items[4].asNum();
        st.items[4] = num(idx + 1);
        if (st.items[2].isCall()) {
            const mapped = st.items[2].asCall().callWithReceiver(st.items[3], &.{ val, num(idx) });
            if (pending != null) {
                mapped.drop();
                return rejectFromAsync(st, Flow.caught(), true);
            }

            const mp = PromiseBuiltin.resolveValue(mapped);
            defer mp.drop();
            const on_ok = Callable.make(fromAsyncMapOk, 1, 0, &.{st.read()});
            const on_err = Callable.make(fromAsyncMapErr, 1, 0, &.{st.read()});
            PromiseBuiltin.attachReaction(mp.asCol(), .{ .on_fulfilled = on_ok, .on_rejected = on_err });
            return .undef;
        }

        pushFromAsyncOut(st.items[1].asCol(), val);
        pumpFromAsync(st);
        return .undef;
    }

    fn fromAsyncStepErr(frame: Frame) V {
        defer frame.releaseExtra(1);
        const err = Builtins.arg(frame.args, 0);
        const st = frame.env[0].asCol();
        if (st.items[5].isUndef()) {
            err.drop();
            return .undef;
        }

        return rejectFromAsync(st, err, false);
    }

    fn pumpFromAsync(st: *Collection) void {
        const step_p = AsyncIterOps.callMethod(st.items[0], 0, .undef);
        defer step_p.drop();
        const on_ok = Callable.make(fromAsyncStepOk, 1, 0, &.{st.read()});
        const on_err = Callable.make(fromAsyncStepErr, 1, 0, &.{st.read()});
        PromiseBuiltin.attachReaction(step_p.asCol(), .{ .on_fulfilled = on_ok, .on_rejected = on_err });
    }

    fn isDirectAsyncIterable(items: V) bool {
        if (!items.isCol()) return false;
        const c = items.asCol();
        if (c.kind == .async_frame and c.data.async_frame.?.gen_mode == .async_gen) {
            return true;
        }

        if (comptime feat.symbol) {
            if (c.kind == .object) {
                if (c.lookupSymbol(SymbolRuntime.ASYNC_ITERATOR_ID)) |slot| {
                    if (slot.isCall()) return true;
                }
            }
        }

        if (comptime feat.streams) {
            if (c.kind == .node_stream or c.kind == .readline) return true;
            if (c.kind == .web_stream and c.data.web_stream.?.kind == .readable) {
                return true;
            }
        }

        if (comptime feat.fs_os) {
            if (c.kind == .fs_dir) return true;
        }

        return false;
    }

    fn arrayLikeToArray(items: V) ?V {
        const len_v = Collection.getBorrowed(items, str("length"));
        defer len_v.drop();
        if (pending != null) return null;
        const raw = if (len_v.isUndef()) 0.0 else NumberBuiltin.toNumber(len_v);
        const int_len = if (std.math.isNan(raw)) 0.0 else @trunc(raw);
        const len: usize = if (int_len <= 0 or !std.math.isFinite(int_len))
            0
        else
            @intFromFloat(@min(int_len, 4294967295.0));
        var pack: Pack = .{};
        defer pack.free();
        for (0..len) |i| {
            const elem = Collection.getBorrowed(items, Builtins.size(i));
            if (pending != null) {
                elem.drop();
                Builtins.release(pack.values.items);
                return null;
            }

            pack.add(elem);
        }

        return Collection.make(true, pack.values.items);
    }

    pub fn arrayFromAsync(args: []const V) V {
        if (!use_arc) fail("Promise and async require ARC");
        defer Builtins.release(args);
        const items = Builtins.arg(args, 0);
        const map_v = Builtins.arg(args, 1);
        const this_arg = Builtins.arg(args, 2);
        if (!map_v.isUndef() and !map_v.isCall()) {
            const err = Flow.makeNamedError("TypeError", str("Array.fromAsync mapFn must be a function"));
            return AsyncIterOps.rejectedPromise(err);
        }
        if (items.isNil() or items.isUndef()) {
            const err = Flow.makeNamedError("TypeError", str("Cannot convert undefined or null to object"));
            return AsyncIterOps.rejectedPromise(err);
        }
        if (comptime feat.symbol) {
            if (items.isCol() and items.asCol().kind == .object) {
                if (items.asCol().lookupSymbol(SymbolRuntime.ASYNC_ITERATOR_ID)) |slot| {
                    if (!slot.isUndef() and !slot.isNil() and !slot.isCall()) {
                        const msg = "Symbol.asyncIterator is not a function";
                        const err = Flow.makeNamedError("TypeError", str(msg));
                        return AsyncIterOps.rejectedPromise(err);
                    }
                }
            }
        }

        const iter_v: V = blk: {
            if (isDirectAsyncIterable(items) or Iterator.canIterate(items)) {
                break :blk AsyncIterOps.init(items.read());
            }

            if (items.isCol() and items.asCol().kind == .object) {
                if (comptime feat.symbol) {
                    if (items.asCol().lookupSymbol(SymbolRuntime.ITERATOR_ID)) |slot| {
                        if (!slot.isUndef() and !slot.isNil() and !slot.isCall()) {
                            const msg = "Symbol.iterator is not a function";
                            const err = Flow.makeNamedError("TypeError", str(msg));
                            return AsyncIterOps.rejectedPromise(err);
                        }
                    }
                }

                const arr = arrayLikeToArray(items) orelse return AsyncIterOps.rejectedPromise(Flow.caught());
                break :blk AsyncIterOps.init(arr);
            }

            const empty_p = Collection.makePromise();
            PromiseBuiltin.resolvePromise(empty_p.asCol(), Collection.make(true, &.{}));
            return empty_p;
        };
        if (pending != null) {
            iter_v.drop();
            return AsyncIterOps.rejectedPromise(Flow.caught());
        }

        const out_p = Collection.makePromise();
        const st = Collection.make(true, &.{
            iter_v,
            Collection.make(true, &.{}),
            map_v.read(),
            this_arg.read(),
            num(0),
            out_p.read(),
        });
        defer st.drop();
        pumpFromAsync(st.asCol());
        return out_p;
    }
};
// @jex-rt:end
