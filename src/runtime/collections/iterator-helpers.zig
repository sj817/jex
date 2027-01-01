// ES2025 Iterator.from and lazy/eager Iterator.prototype helper methods.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Class = _zls.Class;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const GeneratorOps = _zls.GeneratorOps;
const Iterator = _zls.Iterator;
const IteratorComb = _zls.IteratorComb;
const LangOps = _zls.LangOps;
const NumberBuiltin = _zls.NumberBuiltin;
const SymbolRuntime = _zls.SymbolRuntime;
const V = _zls.V;
const boolean = _zls.boolean;
const str = _zls.str;
var pending: ?V = null;
// @jex-zls:end
pub const IteratorHelpers = struct {
    const eq = std.mem.eql;
    const HELPER_KEY = "\x00iter_helper";

    fn isHelperObj(c: *Collection) bool {
        return c.kind == .object and c.lookup(HELPER_KEY) != null;
    }

    fn isSyncGen(c: *Collection) bool {
        if (comptime feat.async_rt) {
            return c.kind == .async_frame and c.data.async_frame.?.gen_mode == .sync_gen;
        }
        return false;
    }

    fn makeIterResult(val: V, done: bool) V {
        return Collection.make(false, &.{ str("value"), val, str("done"), boolean(done) });
    }

    fn finishSrc(st: *Collection) V {
        st.items[0].replace(.undef);
        if (pending != null) return .undef;
        return makeIterResult(.undef, true);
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
            if (hasNext(ic)) {
                if (wrap_plain_iter) return wrapIterObj(iter_obj);
                return iter_obj;
            }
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
            if (comptime feat.symbol) {
                if (c.lookupSymbol(SymbolRuntime.ITERATOR_ID)) |slot| {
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
                }
            }

            if (hasNext(c)) {
                if (wrap_plain_iter) return wrapIterObj(src.read());
                return src.read();
            }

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

        const msg = "Iterator.from argument is not iterable or an iterator";
        return toIterator(Builtins.arg(args, 0), true, msg) orelse .undef;
    }

    fn stepOne(src: V) ?V {
        if (pending != null or !src.isCol()) return null;
        const c = src.asCol();
        if (c.kind == .iterator) return c.data.iter.?.step();
        if (comptime feat.async_rt) {
            if (isSyncGen(c)) {
                return GeneratorOps.iterNextStep(src);
            }
        }

        if (c.kind != .object) return null;
        const res = invokeNextRaw(src) orelse return null;
        defer res.drop();

        if (!res.isCol() or res.asCol().kind != .object) {
            _ = Flow.throwError("TypeError", "Iterator result is not an object");
            return null;
        }

        const done_v = LangOps.readOwnProp(res, "done") orelse V.undef;
        defer done_v.drop();

        if (pending != null or done_v.truthy()) return null;
        const val_v = LangOps.readOwnProp(res, "value") orelse V.undef;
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

    fn method(comptime name: []const u8, base: V, args: []const V) ?V {
        if (comptime eq(u8, name, "map")) {
            const msg = "Iterator.map mapper must be a function";
            return IteratorComb.makeLazyCb(IteratorComb.mapNextThunk, msg, false, base, args);
        }

        if (comptime eq(u8, name, "filter")) {
            const msg = "Iterator.filter predicate must be a function";
            return IteratorComb.makeLazyCb(IteratorComb.filterNextThunk, msg, false, base, args);
        }

        if (comptime eq(u8, name, "flatMap")) {
            const msg = "Iterator.flatMap mapper must be a function";
            return IteratorComb.makeLazyCb(IteratorComb.flatMapNextThunk, msg, true, base, args);
        }

        if (comptime eq(u8, name, "take")) {
            const msg = "Iterator.take limit must be non-negative";
            return IteratorComb.makeLazyLimit(IteratorComb.takeNextThunk, msg, base, args);
        }

        if (comptime eq(u8, name, "drop")) {
            const msg = "Iterator.drop limit must be non-negative";
            return IteratorComb.makeLazyLimit(IteratorComb.dropNextThunk, msg, base, args);
        }

        if (comptime eq(u8, name, "toArray")) return IteratorComb.toArray(base);
        if (comptime eq(u8, name, "forEach")) return IteratorComb.forEach(base, args);
        if (comptime eq(u8, name, "reduce")) return IteratorComb.reduce(base, args);
        if (comptime eq(u8, name, "some")) return IteratorComb.predicate(.some, base, args);
        if (comptime eq(u8, name, "every")) return IteratorComb.predicate(.every, base, args);
        if (comptime eq(u8, name, "find")) return IteratorComb.predicate(.find, base, args);
        return null;
    }
};
