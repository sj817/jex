// Lazy combinator thunks and eager consumers for ES2025 Iterator helpers.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const IteratorHelpers = _zls.IteratorHelpers;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const IteratorComb = struct {
    fn mapNextThunk(frame: Frame) V {
        defer Builtins.release(frame.args);

        const st = frame.env[0].asCol();
        if (st.items[0].isUndef()) return IteratorHelpers.makeIterResult(.undef, true);
        const val = IteratorHelpers.stepOne(st.items[0]) orelse return IteratorHelpers.finishSrc(st);
        defer val.drop();

        const idx = st.items[2].asNum();
        st.items[2] = num(idx + 1);
        const mapped = st.items[1].asCall().callback(&.{ val, num(idx) });
        if (pending != null) {
            mapped.drop();
            return IteratorHelpers.finishSrc(st);
        }

        return IteratorHelpers.makeIterResult(mapped, false);
    }

    fn filterNextThunk(frame: Frame) V {
        defer Builtins.release(frame.args);

        const st = frame.env[0].asCol();
        if (st.items[0].isUndef()) return IteratorHelpers.makeIterResult(.undef, true);
        while (true) {
            const val = IteratorHelpers.stepOne(st.items[0]) orelse return IteratorHelpers.finishSrc(st);
            const idx = st.items[2].asNum();
            st.items[2] = num(idx + 1);
            const keep = st.items[1].asCall().callback(&.{ val, num(idx) });
            if (pending != null) {
                keep.drop();
                val.drop();
                return IteratorHelpers.finishSrc(st);
            }

            const pass = keep.truth();
            if (pass) return IteratorHelpers.makeIterResult(val, false);
            val.drop();
        }
    }

    fn takeNextThunk(frame: Frame) V {
        defer Builtins.release(frame.args);

        const st = frame.env[0].asCol();
        const rem = st.items[1].asNum();
        if (rem == 0 or st.items[0].isUndef()) {
            st.items[0].replace(.undef);
            return IteratorHelpers.makeIterResult(.undef, true);
        }

        if (!std.math.isInf(rem)) st.items[1] = num(rem - 1);
        const val = IteratorHelpers.stepOne(st.items[0]) orelse return IteratorHelpers.finishSrc(st);
        return IteratorHelpers.makeIterResult(val, false);
    }

    fn dropNextThunk(frame: Frame) V {
        defer Builtins.release(frame.args);

        const st = frame.env[0].asCol();
        if (st.items[0].isUndef()) return IteratorHelpers.makeIterResult(.undef, true);
        var rem = st.items[1].asNum();
        while (rem > 0) {
            if (!std.math.isInf(rem)) {
                rem -= 1;
                st.items[1] = num(rem);
            }

            const skipped = IteratorHelpers.stepOne(st.items[0]) orelse {
                st.items[1] = num(0);
                return IteratorHelpers.finishSrc(st);
            };
            skipped.drop();
        }

        const val = IteratorHelpers.stepOne(st.items[0]) orelse return IteratorHelpers.finishSrc(st);
        return IteratorHelpers.makeIterResult(val, false);
    }

    fn flatMapNextThunk(frame: Frame) V {
        defer Builtins.release(frame.args);

        const st = frame.env[0].asCol();
        if (st.items[0].isUndef() and st.items[3].isUndef()) {
            return IteratorHelpers.makeIterResult(.undef, true);
        }

        while (true) {
            if (!st.items[3].isUndef()) {
                if (IteratorHelpers.stepOne(st.items[3])) |inner_val| {
                    return IteratorHelpers.makeIterResult(inner_val, false);
                }
                st.items[3].replace(.undef);
                if (pending != null) return IteratorHelpers.finishSrc(st);
            }

            if (st.items[0].isUndef()) return IteratorHelpers.makeIterResult(.undef, true);
            const outer = IteratorHelpers.stepOne(st.items[0]) orelse return IteratorHelpers.finishSrc(st);
            defer outer.drop();

            const idx = st.items[2].asNum();
            st.items[2] = num(idx + 1);
            const mapped = st.items[1].asCall().callback(&.{ outer, num(idx) });
            if (pending != null) {
                mapped.drop();
                return IteratorHelpers.finishSrc(st);
            }

            defer mapped.drop();

            const err_msg = "Iterator.flatMap mapper must return an iterable or iterator";
            const inner_iter = IteratorHelpers.toIterator(mapped, false, err_msg) orelse
                return IteratorHelpers.finishSrc(st);
            if (comptime @hasDecl(feat, "strict_acyclic") and feat.strict_acyclic) {
                if (inner_iter.storage()) |node| {
                    Collection.epoch += 1;
                    if (node.reaches(st)) {
                        inner_iter.drop();
                        fail("cyclic reference");
                    }
                }
            }

            st.items[3].replace(inner_iter);
        }
    }

    fn makeLazyCb(
        comptime thunk: *const fn (Frame) V,
        comptime err_msg: []const u8,
        comptime with_inner: bool,
        base: V,
        args: []const V,
    ) V {
        if (!use_arc) fail("Iterator helpers require ARC");
        const cb = Builtins.arg(args, 0);
        if (!cb.isCall()) return Flow.throwError("TypeError", err_msg);
        const st = if (with_inner)
            Collection.make(true, &.{ base.read(), cb.read(), num(0), .undef })
        else
            Collection.make(true, &.{ base.read(), cb.read(), num(0) });
        return IteratorHelpers.makeHelper(Callable.make(thunk, 0, 0, &.{st}));
    }

    fn makeLazyLimit(
        comptime thunk: *const fn (Frame) V,
        comptime err_msg: []const u8,
        base: V,
        args: []const V,
    ) V {
        if (!use_arc) fail("Iterator helpers require ARC");
        const limit = IteratorHelpers.parseLimit(Builtins.arg(args, 0), err_msg) orelse return .undef;
        const st = Collection.make(true, &.{ base.read(), num(limit) });
        return IteratorHelpers.makeHelper(Callable.make(thunk, 0, 0, &.{st}));
    }

    fn toArray(base: V) V {
        var items: std.ArrayList(V) = .empty;
        defer items.deinit(allocator);

        while (IteratorHelpers.stepOne(base)) |val| {
            items.append(allocator, val) catch @panic("out of memory");
        }

        if (pending != null) {
            Builtins.release(items.items);
            return .undef;
        }

        return Collection.make(true, items.items);
    }

    fn forEach(base: V, args: []const V) V {
        const cb = Builtins.arg(args, 0);
        if (!cb.isCall()) {
            return Flow.throwError("TypeError", "Iterator.forEach callback must be a function");
        }

        var idx: usize = 0;
        while (IteratorHelpers.stepOne(base)) |val| : (idx += 1) {
            defer val.drop();

            cb.asCall().callback(&.{ val, Builtins.size(idx) }).drop();
            if (pending != null) return .undef;
        }

        return .undef;
    }

    fn reduce(base: V, args: []const V) V {
        const cb = Builtins.arg(args, 0);
        if (!cb.isCall()) {
            return Flow.throwError("TypeError", "Iterator.reduce reducer must be a function");
        }

        var acc: V = .undef;
        var idx: usize = 0;
        if (args.len >= 2) {
            acc = args[1].read();
        } else {
            acc = IteratorHelpers.stepOne(base) orelse {
                if (pending != null) return .undef;
                return Flow.throwError("TypeError", "Reduce of empty iterator with no initial value");
            };
            idx = 1;
        }

        while (IteratorHelpers.stepOne(base)) |val| : (idx += 1) {
            defer val.drop();

            const next = cb.asCall().callback(&.{ acc, val, Builtins.size(idx) });
            acc.replace(next);
            if (pending != null) {
                acc.drop();
                return .undef;
            }
        }

        if (pending != null) {
            acc.drop();
            return .undef;
        }

        return acc;
    }

    fn predicate(comptime mode: enum { some, every, find }, base: V, args: []const V) V {
        const cb = Builtins.arg(args, 0);
        if (!cb.isCall()) {
            const msg = switch (mode) {
                .some => "Iterator.some predicate must be a function",
                .every => "Iterator.every predicate must be a function",
                .find => "Iterator.find predicate must be a function",
            };
            return Flow.throwError("TypeError", msg);
        }

        var idx: usize = 0;
        while (IteratorHelpers.stepOne(base)) |val| : (idx += 1) {
            const res = cb.asCall().callback(&.{ val, Builtins.size(idx) });
            if (pending != null) {
                res.drop();
                val.drop();
                return .undef;
            }

            const pass = res.truth();
            switch (mode) {
                .some => {
                    val.drop();
                    if (pass) return boolean(true);
                },
                .every => {
                    val.drop();
                    if (!pass) return boolean(false);
                },
                .find => {
                    if (pass) return val;
                    val.drop();
                },
            }
        }

        if (pending != null) return .undef;
        return switch (mode) {
            .some => boolean(false),
            .every => boolean(true),
            .find => .undef,
        };
    }
};
