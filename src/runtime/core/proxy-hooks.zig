// Optional Proxy integration hooks for Iterator, Pack, Objects, CollectionOps, and Builtins (pruned when !feat.proxy).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const BigIntBuiltin = _zls.BigIntBuiltin;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const IterMode = _zls.IterMode;
const Iterator = _zls.Iterator;
const LangOps = _zls.LangOps;
const Pack = _zls.Pack;
const ProxyOps = _zls.ProxyOps;
const SymbolRuntime = _zls.SymbolRuntime;
const V = _zls.V;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const ProxyHooks = struct {
    const eq = std.mem.eql;

    fn canIterateProxy(v: V) bool {
        const p = v.collection.data.proxy.?;
        if (p.revoked) return false;
        if (Iterator.canIterate(p.target)) return true;
        if (comptime feat.symbol) {
            const sym = SymbolRuntime.makeWellKnown(SymbolRuntime.ITERATOR_ID, "Symbol.iterator");
            defer sym.drop();
            const meth = ProxyOps.trapGet(v, sym, v);
            defer meth.drop();
            if (pending != null) return false;
            return ProxyOps.isCallableTarget(meth);
        }
        return false;
    }

    fn callProxySymIterator(source: V) ?V {
        if (comptime !feat.symbol) return null;
        const sym = SymbolRuntime.makeWellKnown(SymbolRuntime.ITERATOR_ID, "Symbol.iterator");
        defer sym.drop();
        const meth = ProxyOps.trapGet(source, sym, source);
        if (pending != null) {
            meth.drop();
            return .undef;
        }
        if (meth == .undef or meth == .nil) return null;
        defer meth.drop();
        if (meth == .callable) return meth.callable.callWithReceiver(source, &.{});
        if (ProxyOps.isProxy(meth)) return ProxyOps.trapApply(meth, source, &.{});
        _ = Flow.throwError("TypeError", "Symbol.iterator is not a function");
        return .undef;
    }

    fn initProxy(source: V, owned: bool) Iterator {
        const p = source.collection.data.proxy.?;
        if (!p.checkRevoked()) {
            if (owned) source.drop();
            return .{ .source = .undef, .owned = false };
        }
        if (callProxySymIterator(source)) |iter_obj| {
            if (owned) source.drop();
            if (pending != null) {
                iter_obj.drop();
                return .{ .source = .undef, .owned = false };
            }
            return Iterator.wrapIterObj(iter_obj);
        }
        const is_arr = ProxyOps.isArray(source);
        if (pending != null) {
            if (owned) source.drop();
            return .{ .source = .undef, .owned = false };
        }
        if (is_arr.truthy()) return .{ .source = source, .owned = owned };
        if (!p.checkRevoked()) {
            if (owned) source.drop();
            return .{ .source = .undef, .owned = false };
        }
        const target = p.target.read();
        if (owned) source.drop();
        return Iterator.initMode(target, true);
    }

    fn makeForOfProxy(src: V) V {
        const p = src.collection.data.proxy.?;
        if (!p.checkRevoked()) {
            src.drop();
            return .undef;
        }
        if (callProxySymIterator(src)) |iter_obj| {
            src.drop();
            if (pending != null) {
                iter_obj.drop();
                return .undef;
            }
            return iter_obj;
        }
        const is_arr = ProxyOps.isArray(src);
        if (pending != null) {
            src.drop();
            return .undef;
        }
        if (is_arr.truthy()) {
            var pack: Pack = .{};
            defer pack.free();
            pack.expand(src);
            if (pending != null) {
                Builtins.release(pack.values.items);
                return .undef;
            }
            const arr = Collection.make(true, pack.values.items);
            defer arr.drop();
            return Collection.makeIterator(arr.collection, .values);
        }
        if (!p.checkRevoked()) {
            src.drop();
            return .undef;
        }
        const target = p.target.read();
        src.drop();
        return Collection.makeForOf(target);
    }

    fn nextStepProxy(step_v: V) ?V {
        const done_v = ProxyOps.trapGet(step_v, str("done"), step_v);
        defer done_v.drop();
        if (pending != null or done_v.truthy()) return null;
        const val_v = ProxyOps.trapGet(step_v, str("value"), step_v);
        if (pending != null) {
            val_v.drop();
            return null;
        }
        return val_v;
    }

    fn nextArrayProxy(self: *Iterator, v: V) ?V {
        const len_v = ProxyOps.trapGet(v, str("length"), v);
        defer len_v.drop();
        if (pending != null) return null;
        const raw = if (len_v == .undef) 0.0 else Builtins.integer(len_v);
        const len: usize = if (raw <= 0 or !std.math.isFinite(raw)) 0 else @intFromFloat(@min(raw, 4294967295.0));
        if (self.index >= len) return null;
        const idx = self.index;
        self.index += 1;
        const elem = ProxyOps.trapGet(v, Builtins.size(idx), v);
        if (pending != null) {
            elem.drop();
            return null;
        }
        return elem;
    }

    fn isNonEnumTargetKey(proxy_v: V, key: []const u8) bool {
        var cur = proxy_v;
        var depth: u8 = 0;
        while (ProxyOps.isProxy(cur) and depth < 32) : (depth += 1) {
            const p = cur.collection.data.proxy.?;
            if (p.revoked) return false;
            cur = p.target;
        }
        if (cur == .collection) {
            if (cur.collection.kind == .array and eq(u8, key, "length")) return true;
            if (cur.collection.kind == .regexp and eq(u8, key, "lastIndex")) return true;
            if (cur.collection.kind == .object and cur.collection.is_error and LangOps.isErrorHiddenKey(cur.collection, key)) return true;
        }
        return false;
    }

    fn mergeProxy(pack: *Pack, v: V, excluded: []const V) void {
        const keys = ProxyOps.trapOwnKeys(v) orelse return;
        defer {
            Builtins.release(keys);
            allocator.free(keys);
        }
        pfields: for (keys) |kv| {
            if (kv == .str and isNonEnumTargetKey(v, kv.str.bytes)) continue;
            for (excluded) |ex| if (ProxyOps.keyEqual(ex, kv)) continue :pfields;
            const val = ProxyOps.trapGet(v, kv, v);
            if (pending != null) {
                val.drop();
                return;
            }
            pack.field(kv.read(), val);
        }
    }

    fn proxyEnum(comptime mode: IterMode, obj: V, out_items: *std.ArrayList(V)) bool {
        const keys = ProxyOps.trapOwnKeys(obj) orelse return false;
        defer {
            Builtins.release(keys);
            allocator.free(keys);
        }
        for (keys) |kv| {
            if (kv != .str or isNonEnumTargetKey(obj, kv.str.bytes)) continue;
            if (comptime mode == .keys) {
                out_items.append(allocator, kv.read()) catch @panic("out of memory");
            } else {
                const val = ProxyOps.trapGet(obj, kv, obj);
                if (pending != null) {
                    val.drop();
                    Builtins.release(out_items.items);
                    return false;
                }
                const item: V = if (comptime mode == .values) val else Collection.make(true, &.{ kv.read(), val });
                out_items.append(allocator, item) catch @panic("out of memory");
            }
        }
        return true;
    }

    fn assignFromProxy(dst: *Collection, src: V) bool {
        const keys = ProxyOps.trapOwnKeys(src) orelse return false;
        defer {
            Builtins.release(keys);
            allocator.free(keys);
        }
        for (keys) |kv| {
            if (kv == .str and isNonEnumTargetKey(src, kv.str.bytes)) continue;
            const val = ProxyOps.trapGet(src, kv, src);
            if (pending != null) {
                val.drop();
                return false;
            }
            dst.assignProp(kv.read(), val);
            if (pending != null) return false;
        }
        return true;
    }

    fn stepFieldProxy(base: V, key: V, inc: bool, prefix: bool) V {
        const cur = ProxyOps.trapGet(base, key, base);
        if (pending != null) {
            cur.drop();
            return .undef;
        }
        if (comptime feat.bigint) if (cur == .collection and cur.collection.kind == .bigint) {
            const next_b = BigIntBuiltin.stepOne(cur.collection, inc);
            if (!ProxyOps.trapSet(base, key, next_b, base) and pending == null) {
                _ = Flow.throwError("TypeError", "'set' on proxy: trap returned falsish");
            }
            if (pending != null) {
                cur.drop();
                next_b.drop();
                return .undef;
            }
            if (prefix) {
                cur.drop();
                return next_b;
            }
            next_b.drop();
            return cur;
        };
        const old_n = cur.number();
        const next_v = num(if (inc) old_n + 1 else old_n - 1);
        if (!ProxyOps.trapSet(base, key, next_v, base) and pending == null) {
            _ = Flow.throwError("TypeError", "'set' on proxy: trap returned falsish");
        }
        if (pending != null) return .undef;
        return if (prefix) next_v else num(old_n);
    }

    fn defineProxy(base: V, key: V, value: V) void {
        defer value.drop();
        if (!ProxyOps.trapSet(base, key, value, base) and pending == null) {
            _ = Flow.throwError("TypeError", "'set' on proxy: trap returned falsish");
        }
    }

    fn callProxyMethod(comptime name: []const u8, base: V, args: []const V) V {
        defer base.drop();
        const prop = ProxyOps.trapGet(base, str(name), base);
        if (pending != null) {
            prop.drop();
            Builtins.release(args);
            return .undef;
        }
        defer prop.drop();
        if (prop == .callable) return prop.callable.callWithReceiver(base, args);
        if (ProxyOps.isProxy(prop)) return ProxyOps.trapApply(prop, base, args);
        Builtins.release(args);
        return Flow.throwError("TypeError", "Property is not a function");
    }
};
