// ES2025 Iterator.from and lazy/eager Iterator.prototype helper methods.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Class = _zls.Class;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const GeneratorOps = _zls.GeneratorOps;
const Iterator = _zls.Iterator;
const LangOps = _zls.LangOps;
const NumberBuiltin = _zls.NumberBuiltin;
const SymbolRuntime = _zls.SymbolRuntime;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const IteratorHelpers = struct {
    const eq = std.mem.eql;
    const HELPER_KEY = "\x00iter_helper";

    fn isHelperObj(c: *Collection) bool {
        return c.kind == .object and c.lookup(HELPER_KEY) != null;
    }
    fn isSyncGen(c: *Collection) bool {
        return if (comptime feat.async_rt) c.kind == .async_frame and c.data.async_frame.?.gen_mode == .sync_gen else false;
    }
    fn makeIterResult(val: V, done: bool) V {
        return Collection.make(false, &.{ str("value"), val, str("done"), boolean(done) });
    }
    fn finishSrc(st: *Collection) V {
        st.items[0].replace(.undef);
        return if (pending != null) .undef else makeIterResult(.undef, true);
    }
    fn selfIterThunk(frame: Frame) V {
        defer Builtins.release(frame.args);
        return frame.receiver.read();
    }
    fn makeHelper(next_fn: V) V {
        if (comptime feat.symbol) {
            return Collection.make(false, &.{
                str(HELPER_KEY),
                boolean(true),
                str("next"),
                next_fn,
                SymbolRuntime.makeWellKnown(SymbolRuntime.ITERATOR_ID, "Symbol.iterator"),
                Callable.make(selfIterThunk, 0, 0, &.{}),
            });
        }
        return Collection.make(false, &.{ str(HELPER_KEY), boolean(true), str("next"), next_fn });
    }
    fn findClassNext(c: *Collection) ?*const fn (Frame) V {
        if (c.is_class) return null;
        var cursor = c.class_id;
        while (cursor) |id| : (cursor = Class.table[id].parent) {
            if (Class.find(id, .method, "next")) |m| return m.code;
        }
        return null;
    }
    fn hasNext(c: *Collection) bool {
        if (c.kind != .object) return false;
        if (c.lookup("next")) |slot| return slot.isCall();
        if (LangOps.lookupAccessor(c, "\x00g:", "next") != null) return true;
        return findClassNext(c) != null;
    }
    fn invokeNextRaw(src: V) ?V {
        const c = src.asCol();
        if (LangOps.readOwnProp(src, "next")) |fn_val| {
            defer fn_val.drop();
            if (pending != null) return null;
            if (!fn_val.isCall()) {
                _ = Flow.throwError("TypeError", "Iterator next is not callable");
                return null;
            }
            const res = fn_val.asCall().callWithReceiver(src, &.{});
            if (pending != null) {
                res.drop();
                return null;
            }
            return res;
        }
        if (findClassNext(c)) |code| {
            const res = code(.{ .receiver = src, .args = &.{} });
            if (pending != null) {
                res.drop();
                return null;
            }
            return res;
        }
        _ = Flow.throwError("TypeError", "Iterator next is not callable");
        return null;
    }
    fn forwardNextThunk(frame: Frame) V {
        defer Builtins.release(frame.args);
        return invokeNextRaw(frame.env[0]) orelse .undef;
    }
    fn wrapIterObj(inner: V) V {
        return makeHelper(Callable.make(forwardNextThunk, 0, 0, &.{inner}));
    }
    fn wrapReturnedIter(iter_obj: V, comptime wrap_plain_iter: bool) ?V {
        if (iter_obj.isCol()) {
            const ic = iter_obj.asCol();
            if (ic.kind == .iterator or isSyncGen(ic) or isHelperObj(ic)) return iter_obj;
            if (hasNext(ic)) return if (wrap_plain_iter) wrapIterObj(iter_obj) else iter_obj;
        }
        iter_obj.drop();
        _ = Flow.throwError("TypeError", "Symbol.iterator did not return an iterator");
        return null;
    }
    fn toIterator(src: V, comptime wrap_plain_iter: bool, comptime err_msg: []const u8) ?V {
        if (src.isStr()) return Collection.makeForOf(src.read());
        if (!src.isCol()) {
            _ = Flow.throwError("TypeError", err_msg);
            return null;
        }
        const c = src.asCol();
        if (c.kind == .iterator or isSyncGen(c) or isHelperObj(c)) return src.read();
        if (c.kind == .object) {
            if (comptime feat.symbol) if (c.lookupSymbol(SymbolRuntime.ITERATOR_ID)) |slot| {
                if (!slot.isUndef() and !slot.isNil()) {
                    if (!slot.isCall()) {
                        _ = Flow.throwError("TypeError", "Symbol.iterator is not callable");
                        return null;
                    }
                    const fn_val = slot.read();
                    defer fn_val.drop();
                    const iter_obj = fn_val.asCall().callWithReceiver(src, &.{});
                    if (pending != null) {
                        iter_obj.drop();
                        return null;
                    }
                    return wrapReturnedIter(iter_obj, wrap_plain_iter);
                }
            };
            if (hasNext(c)) return if (wrap_plain_iter) wrapIterObj(src.read()) else src.read();
            _ = Flow.throwError("TypeError", err_msg);
            return null;
        }
        if (Iterator.canIterate(src)) {
            const it = Collection.makeForOf(src.read());
            if (pending != null) {
                it.drop();
                return null;
            }
            return it;
        }
        _ = Flow.throwError("TypeError", err_msg);
        return null;
    }
    fn from(args: []const V) V {
        defer Builtins.release(args);
        return toIterator(Builtins.arg(args, 0), true, "Iterator.from argument is not iterable or an iterator") orelse .undef;
    }
    fn stepOne(src: V) ?V {
        if (pending != null or !src.isCol()) return null;
        const c = src.asCol();
        if (c.kind == .iterator) return c.data.iter.?.step();
        if (comptime feat.async_rt) if (isSyncGen(c)) return GeneratorOps.iterNextStep(src);
        if (c.kind != .object) return null;
        const res = invokeNextRaw(src) orelse return null;
        defer res.drop();
        if (!res.isCol() or res.asCol().kind != .object) {
            _ = Flow.throwError("TypeError", "Iterator result is not an object");
            return null;
        }
        const done_v = LangOps.readOwnProp(res, "done") orelse .undef;
        defer done_v.drop();
        if (pending != null or done_v.truthy()) return null;
        const val_v = LangOps.readOwnProp(res, "value") orelse .undef;
        if (pending != null) {
            val_v.drop();
            return null;
        }
        return val_v;
    }
    fn parseLimit(v: V, comptime err_msg: []const u8) ?f64 {
        if (v.isCall() or (v.isCol() and v.asCol().kind != .date)) {
            _ = Flow.throwError("TypeError", "Iterator limit must be a number");
            return null;
        }
        const raw = NumberBuiltin.toNumber(v);
        const n = if (std.math.isInf(raw)) raw else @trunc(raw);
        if (std.math.isNan(raw) or n < 0) {
            _ = Flow.throwError("RangeError", err_msg);
            return null;
        }
        return if (n == 0) 0.0 else n;
    }
    fn mapNextThunk(frame: Frame) V {
        defer Builtins.release(frame.args);
        const st = frame.env[0].asCol();
        if (st.items[0].isUndef()) return makeIterResult(.undef, true);
        const val = stepOne(st.items[0]) orelse return finishSrc(st);
        defer val.drop();
        const idx = st.items[2].asNum();
        st.items[2] = num(idx + 1);
        const mapped = st.items[1].asCall().callback(&.{ val, num(idx) });
        if (pending != null) {
            mapped.drop();
            return finishSrc(st);
        }
        return makeIterResult(mapped, false);
    }
    fn filterNextThunk(frame: Frame) V {
        defer Builtins.release(frame.args);
        const st = frame.env[0].asCol();
        if (st.items[0].isUndef()) return makeIterResult(.undef, true);
        while (true) {
            const val = stepOne(st.items[0]) orelse return finishSrc(st);
            const idx = st.items[2].asNum();
            st.items[2] = num(idx + 1);
            const keep = st.items[1].asCall().callback(&.{ val, num(idx) });
            if (pending != null) {
                keep.drop();
                val.drop();
                return finishSrc(st);
            }
            const pass = keep.truth();
            keep.drop();
            if (pass) return makeIterResult(val, false);
            val.drop();
        }
    }
    fn takeNextThunk(frame: Frame) V {
        defer Builtins.release(frame.args);
        const st = frame.env[0].asCol();
        const rem = st.items[1].asNum();
        if (rem == 0 or st.items[0].isUndef()) {
            st.items[0].replace(.undef);
            return makeIterResult(.undef, true);
        }
        if (!std.math.isInf(rem)) st.items[1] = num(rem - 1);
        const val = stepOne(st.items[0]) orelse return finishSrc(st);
        return makeIterResult(val, false);
    }
    fn dropNextThunk(frame: Frame) V {
        defer Builtins.release(frame.args);
        const st = frame.env[0].asCol();
        if (st.items[0].isUndef()) return makeIterResult(.undef, true);
        var rem = st.items[1].asNum();
        while (rem > 0) {
            if (!std.math.isInf(rem)) {
                rem -= 1;
                st.items[1] = num(rem);
            }
            const skipped = stepOne(st.items[0]) orelse {
                st.items[1] = num(0);
                return finishSrc(st);
            };
            skipped.drop();
        }
        const val = stepOne(st.items[0]) orelse return finishSrc(st);
        return makeIterResult(val, false);
    }
    fn flatMapNextThunk(frame: Frame) V {
        defer Builtins.release(frame.args);
        const st = frame.env[0].asCol();
        if (st.items[0].isUndef() and st.items[3].isUndef()) return makeIterResult(.undef, true);
        while (true) {
            if (!st.items[3].isUndef()) {
                if (stepOne(st.items[3])) |inner_val| return makeIterResult(inner_val, false);
                st.items[3].replace(.undef);
                if (pending != null) return finishSrc(st);
            }
            if (st.items[0].isUndef()) return makeIterResult(.undef, true);
            const outer = stepOne(st.items[0]) orelse return finishSrc(st);
            defer outer.drop();
            const idx = st.items[2].asNum();
            st.items[2] = num(idx + 1);
            const mapped = st.items[1].asCall().callback(&.{ outer, num(idx) });
            if (pending != null) {
                mapped.drop();
                return finishSrc(st);
            }
            defer mapped.drop();
            const inner_iter = toIterator(mapped, false, "Iterator.flatMap mapper must return an iterable or iterator") orelse return finishSrc(st);
            if (inner_iter.storage()) |node| {
                Collection.epoch += 1;
                if (node.reaches(st)) {
                    inner_iter.drop();
                    fail("cyclic reference");
                }
            }
            st.items[3].replace(inner_iter);
        }
    }
    fn makeLazyCb(comptime thunk: *const fn (Frame) V, comptime err_msg: []const u8, comptime with_inner: bool, base: V, args: []const V) V {
        if (!use_arc) fail("Iterator helpers require ARC");
        const cb = Builtins.arg(args, 0);
        if (!cb.isCall()) return Flow.throwError("TypeError", err_msg);
        const st = if (with_inner)
            Collection.make(true, &.{ base.read(), cb.read(), num(0), .undef })
        else
            Collection.make(true, &.{ base.read(), cb.read(), num(0) });
        return makeHelper(Callable.make(thunk, 0, 0, &.{st}));
    }
    fn makeLazyLimit(comptime thunk: *const fn (Frame) V, comptime err_msg: []const u8, base: V, args: []const V) V {
        if (!use_arc) fail("Iterator helpers require ARC");
        const limit = parseLimit(Builtins.arg(args, 0), err_msg) orelse return .undef;
        const st = Collection.make(true, &.{ base.read(), num(limit) });
        return makeHelper(Callable.make(thunk, 0, 0, &.{st}));
    }
    fn toArray(base: V) V {
        var items: std.ArrayList(V) = .empty;
        defer items.deinit(allocator);
        while (stepOne(base)) |val| {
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
        if (!cb.isCall()) return Flow.throwError("TypeError", "Iterator.forEach callback must be a function");
        var idx: usize = 0;
        while (stepOne(base)) |val| : (idx += 1) {
            defer val.drop();
            cb.asCall().callback(&.{ val, Builtins.size(idx) }).drop();
            if (pending != null) return .undef;
        }
        return .undef;
    }
    fn reduce(base: V, args: []const V) V {
        const cb = Builtins.arg(args, 0);
        if (!cb.isCall()) return Flow.throwError("TypeError", "Iterator.reduce reducer must be a function");
        var acc: V = .undef;
        var idx: usize = 0;
        if (args.len >= 2) {
            acc = args[1].read();
        } else {
            acc = stepOne(base) orelse {
                if (pending != null) return .undef;
                return Flow.throwError("TypeError", "Reduce of empty iterator with no initial value");
            };
            idx = 1;
        }
        while (stepOne(base)) |val| : (idx += 1) {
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
        while (stepOne(base)) |val| : (idx += 1) {
            const res = cb.asCall().callback(&.{ val, Builtins.size(idx) });
            if (pending != null) {
                res.drop();
                val.drop();
                return .undef;
            }
            const pass = res.truth();
            res.drop();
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
    fn method(comptime name: []const u8, base: V, args: []const V) ?V {
        if (comptime eq(u8, name, "map")) return makeLazyCb(mapNextThunk, "Iterator.map mapper must be a function", false, base, args);
        if (comptime eq(u8, name, "filter")) return makeLazyCb(filterNextThunk, "Iterator.filter predicate must be a function", false, base, args);
        if (comptime eq(u8, name, "flatMap")) return makeLazyCb(flatMapNextThunk, "Iterator.flatMap mapper must be a function", true, base, args);
        if (comptime eq(u8, name, "take")) return makeLazyLimit(takeNextThunk, "Iterator.take limit must be non-negative", base, args);
        if (comptime eq(u8, name, "drop")) return makeLazyLimit(dropNextThunk, "Iterator.drop limit must be non-negative", base, args);
        if (comptime eq(u8, name, "toArray")) return toArray(base);
        if (comptime eq(u8, name, "forEach")) return forEach(base, args);
        if (comptime eq(u8, name, "reduce")) return reduce(base, args);
        if (comptime eq(u8, name, "some")) return predicate(.some, base, args);
        if (comptime eq(u8, name, "every")) return predicate(.every, base, args);
        if (comptime eq(u8, name, "find")) return predicate(.find, base, args);
        return null;
    }
};
