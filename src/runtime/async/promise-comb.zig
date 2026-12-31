// Static Promise combinators: resolve, reject, withResolvers, try, all, allSettled, race, any.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const use_arc = _zls.use_arc;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const Iterator = _zls.Iterator;
const Pack = _zls.Pack;
const PromiseBuiltin = _zls.PromiseBuiltin;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var pending: ?V = null;
// @jex-zls:end
pub const PromiseComb = struct {
    fn resolve(args: []const V) V {
        if (!use_arc) fail("Promise and async require ARC");
        defer Builtins.release(args);
        return PromiseBuiltin.resolveValue(Builtins.arg(args, 0).read());
    }
    fn reject(args: []const V) V {
        if (!use_arc) fail("Promise and async require ARC");
        defer Builtins.release(args);
        const p = Collection.makePromise();
        PromiseBuiltin.rejectPromise(p.collection, Builtins.arg(args, 0).read());
        return p;
    }
    fn withResolvers(args: []const V) V {
        if (!use_arc) fail("Promise and async require ARC");
        defer Builtins.release(args);
        const p = Collection.makePromise();
        const pair = PromiseBuiltin.makeResolvers(p.collection);
        return Collection.make(false, &.{ str("promise"), p, str("resolve"), pair.resolve, str("reject"), pair.reject });
    }
    fn tryCall(args: []const V) V {
        if (!use_arc) fail("Promise and async require ARC");
        const p = Collection.makePromise();
        if (args.len == 0 or args[0] != .callable) {
            Builtins.release(args);
            PromiseBuiltin.rejectPromise(p.collection, Flow.makeNamedError("TypeError", str("Promise.try requires a function")));
            return p;
        }
        const fn_v = args[0];
        defer fn_v.drop();
        const res = fn_v.callable.call(args[1..]);
        if (pending != null) {
            res.drop();
            PromiseBuiltin.rejectPromise(p.collection, Flow.caught());
            return p;
        }
        PromiseBuiltin.resolvePromise(p.collection, res);
        return p;
    }

    fn makeAggregateError(errors_arr: V) V {
        const value = Collection.make(false, &.{
            str("name"),    str("AggregateError"),
            str("message"), str("All promises were rejected"),
            str("errors"),  errors_arr,
        });
        value.collection.is_error = true;
        return value;
    }

    fn collectIterable(args: []const V, out: *Pack) ?V {
        const src = Builtins.arg(args, 0);
        if (!Iterator.canIterate(src)) {
            const p = Collection.makePromise();
            PromiseBuiltin.rejectPromise(p.collection, Flow.makeNamedError("TypeError", str("Promise combinator argument is not iterable")));
            return p;
        }
        var iter = Iterator.initBorrowed(src);
        defer iter.deinit();
        while (iter.next()) |item| out.add(item);
        return null;
    }

    fn allOnFulfill(frame: Frame) V {
        defer frame.releaseExtra(1);
        const val = Builtins.arg(frame.args, 0);
        const state = frame.env[0].collection;
        const idx: usize = @intFromFloat(frame.env[1].num);
        if (state.items[3].boolean) {
            val.drop();
            return .undef;
        }
        state.items[2].collection.items[idx].replace(val);
        const rem = state.items[1].num - 1.0;
        state.items[1] = num(rem);
        if (rem == 0.0) {
            state.items[3] = boolean(true);
            PromiseBuiltin.resolvePromise(state.items[0].collection, state.items[2].read());
        }
        return .undef;
    }
    fn allOnReject(frame: Frame) V {
        defer frame.releaseExtra(1);
        const reason = Builtins.arg(frame.args, 0);
        const state = frame.env[0].collection;
        if (state.items[3].boolean) {
            reason.drop();
            return .undef;
        }
        state.items[3] = boolean(true);
        PromiseBuiltin.rejectPromise(state.items[0].collection, reason);
        return .undef;
    }
    fn all(args: []const V) V {
        if (!use_arc) fail("Promise and async require ARC");
        defer Builtins.release(args);
        var pack: Pack = .{};
        defer {
            Builtins.release(pack.values.items);
            pack.free();
        }
        if (collectIterable(args, &pack)) |rej| return rej;
        const out_p = Collection.makePromise();
        const n = pack.values.items.len;
        if (n == 0) {
            PromiseBuiltin.resolvePromise(out_p.collection, Collection.make(true, &.{}));
            return out_p;
        }
        const results = Collection.make(true, &.{});
        results.collection.allocItems(n);
        @memset(results.collection.items, .undef);
        const state = Collection.make(true, &.{ out_p.read(), Builtins.size(n), results, boolean(false) });
        defer state.drop();
        for (pack.values.items, 0..) |item, i| {
            const p = PromiseBuiltin.resolveValue(item.read());
            defer p.drop();
            const on_f = Callable.make(allOnFulfill, 1, 0, &.{ state.read(), Builtins.size(i) });
            const on_r = Callable.make(allOnReject, 1, 0, &.{state.read()});
            PromiseBuiltin.attachReaction(p.collection, .{ .on_fulfilled = on_f, .on_rejected = on_r });
        }
        return out_p;
    }

    fn settledHandler(frame: Frame, fulfilled: bool) V {
        defer frame.releaseExtra(1);
        const val = Builtins.arg(frame.args, 0);
        const state = frame.env[0].collection;
        const idx: usize = @intFromFloat(frame.env[1].num);
        const rec = if (fulfilled)
            Collection.make(false, &.{ str("status"), str("fulfilled"), str("value"), val })
        else
            Collection.make(false, &.{ str("status"), str("rejected"), str("reason"), val });
        state.items[2].collection.items[idx].replace(rec);
        const rem = state.items[1].num - 1.0;
        state.items[1] = num(rem);
        if (rem == 0.0) PromiseBuiltin.resolvePromise(state.items[0].collection, state.items[2].read());
        return .undef;
    }
    fn settledFulfill(frame: Frame) V {
        return settledHandler(frame, true);
    }
    fn settledReject(frame: Frame) V {
        return settledHandler(frame, false);
    }
    fn allSettled(args: []const V) V {
        if (!use_arc) fail("Promise and async require ARC");
        defer Builtins.release(args);
        var pack: Pack = .{};
        defer {
            Builtins.release(pack.values.items);
            pack.free();
        }
        if (collectIterable(args, &pack)) |rej| return rej;
        const out_p = Collection.makePromise();
        const n = pack.values.items.len;
        if (n == 0) {
            PromiseBuiltin.resolvePromise(out_p.collection, Collection.make(true, &.{}));
            return out_p;
        }
        const results = Collection.make(true, &.{});
        results.collection.allocItems(n);
        @memset(results.collection.items, .undef);
        const state = Collection.make(true, &.{ out_p.read(), Builtins.size(n), results });
        defer state.drop();
        for (pack.values.items, 0..) |item, i| {
            const p = PromiseBuiltin.resolveValue(item.read());
            defer p.drop();
            const on_f = Callable.make(settledFulfill, 1, 0, &.{ state.read(), Builtins.size(i) });
            const on_r = Callable.make(settledReject, 1, 0, &.{ state.read(), Builtins.size(i) });
            PromiseBuiltin.attachReaction(p.collection, .{ .on_fulfilled = on_f, .on_rejected = on_r });
        }
        return out_p;
    }

    fn raceFulfill(frame: Frame) V {
        defer frame.releaseExtra(1);
        const val = Builtins.arg(frame.args, 0);
        const state = frame.env[0].collection;
        if (state.items[1].boolean) {
            val.drop();
            return .undef;
        }
        state.items[1] = boolean(true);
        PromiseBuiltin.resolvePromise(state.items[0].collection, val);
        return .undef;
    }
    fn raceReject(frame: Frame) V {
        defer frame.releaseExtra(1);
        const reason = Builtins.arg(frame.args, 0);
        const state = frame.env[0].collection;
        if (state.items[1].boolean) {
            reason.drop();
            return .undef;
        }
        state.items[1] = boolean(true);
        PromiseBuiltin.rejectPromise(state.items[0].collection, reason);
        return .undef;
    }
    fn race(args: []const V) V {
        if (!use_arc) fail("Promise and async require ARC");
        defer Builtins.release(args);
        var pack: Pack = .{};
        defer {
            Builtins.release(pack.values.items);
            pack.free();
        }
        if (collectIterable(args, &pack)) |rej| return rej;
        const out_p = Collection.makePromise();
        const state = Collection.make(true, &.{ out_p.read(), boolean(false) });
        defer state.drop();
        for (pack.values.items) |item| {
            const p = PromiseBuiltin.resolveValue(item.read());
            defer p.drop();
            const on_f = Callable.make(raceFulfill, 1, 0, &.{state.read()});
            const on_r = Callable.make(raceReject, 1, 0, &.{state.read()});
            PromiseBuiltin.attachReaction(p.collection, .{ .on_fulfilled = on_f, .on_rejected = on_r });
        }
        return out_p;
    }

    fn anyFulfill(frame: Frame) V {
        defer frame.releaseExtra(1);
        const val = Builtins.arg(frame.args, 0);
        const state = frame.env[0].collection;
        if (state.items[3].boolean) {
            val.drop();
            return .undef;
        }
        state.items[3] = boolean(true);
        PromiseBuiltin.resolvePromise(state.items[0].collection, val);
        return .undef;
    }
    fn anyReject(frame: Frame) V {
        defer frame.releaseExtra(1);
        const reason = Builtins.arg(frame.args, 0);
        const state = frame.env[0].collection;
        const idx: usize = @intFromFloat(frame.env[1].num);
        if (state.items[3].boolean) {
            reason.drop();
            return .undef;
        }
        state.items[2].collection.items[idx].replace(reason);
        const rem = state.items[1].num - 1.0;
        state.items[1] = num(rem);
        if (rem == 0.0) {
            state.items[3] = boolean(true);
            PromiseBuiltin.rejectPromise(state.items[0].collection, makeAggregateError(state.items[2].read()));
        }
        return .undef;
    }
    fn any(args: []const V) V {
        if (!use_arc) fail("Promise and async require ARC");
        defer Builtins.release(args);
        var pack: Pack = .{};
        defer {
            Builtins.release(pack.values.items);
            pack.free();
        }
        if (collectIterable(args, &pack)) |rej| return rej;
        const out_p = Collection.makePromise();
        const n = pack.values.items.len;
        if (n == 0) {
            PromiseBuiltin.rejectPromise(out_p.collection, makeAggregateError(Collection.make(true, &.{})));
            return out_p;
        }
        const errors = Collection.make(true, &.{});
        errors.collection.allocItems(n);
        @memset(errors.collection.items, .undef);
        const state = Collection.make(true, &.{ out_p.read(), Builtins.size(n), errors, boolean(false) });
        defer state.drop();
        for (pack.values.items, 0..) |item, i| {
            const p = PromiseBuiltin.resolveValue(item.read());
            defer p.drop();
            const on_f = Callable.make(anyFulfill, 1, 0, &.{state.read()});
            const on_r = Callable.make(anyReject, 1, 0, &.{ state.read(), Builtins.size(i) });
            PromiseBuiltin.attachReaction(p.collection, .{ .on_fulfilled = on_f, .on_rejected = on_r });
        }
        return out_p;
    }
};
