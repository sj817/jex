// Core JS language runtime operations: loose equality, in, delete, for..in, accessors, private members, and Error subclassing.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const AsyncResourceOps = _zls.AsyncResourceOps;
const BigIntObj = _zls.BigIntObj;
const Builtins = _zls.Builtins;
const CallStack = _zls.CallStack;
const CallableProps = _zls.CallableProps;
const Class = _zls.Class;
const Collection = _zls.Collection;
const CollectionOps = _zls.CollectionOps;
const Flow = _zls.Flow;
const Iterator = _zls.Iterator;
const NodeEvents = _zls.NodeEvents;
const NodeTestMock = _zls.NodeTestMock;
const NumberBuiltin = _zls.NumberBuiltin;
const Objects = _zls.Objects;
const Pack = _zls.Pack;
const ProxyOps = _zls.ProxyOps;
const ShapeTable = _zls.ShapeTable;
const SymbolRuntime = _zls.SymbolRuntime;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const globalSlot = _zls.globalSlot;
const num = _zls.num;
const plus = _zls.plus;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const LangOps = struct {
    const eq = std.mem.eql;

    fn isBig(v: V) bool {
        if (comptime !feat.bigint) return false;
        return v == .collection and v.collection.kind == .bigint;
    }

    fn bigEqNum(b: *const BigIntObj, n: f64) bool {
        if (!std.math.isFinite(n) or @trunc(n) != n) return false;
        var m = BigIntObj.managedFromFiniteIntF64(n);
        defer m.deinit();
        return b.val.order(m) == .eq;
    }

    fn bigEqStr(b: *const BigIntObj, s: []const u8) bool {
        const parsed = BigIntObj.fromStringBase(s) orelse return false;
        defer parsed.deinit();
        return b.eql(parsed);
    }

    fn looseEqBorrowed(a: V, b: V) bool {
        if (std.meta.activeTag(a) == std.meta.activeTag(b)) return V.same(a, b);
        if ((a == .nil and b == .undef) or (a == .undef and b == .nil)) return true;
        if (a == .boolean) return looseEqBorrowed(num(if (a.boolean) 1 else 0), b);
        if (b == .boolean) return looseEqBorrowed(a, num(if (b.boolean) 1 else 0));
        if (a == .num and b == .str) return a.num == NumberBuiltin.toNumber(b);
        if (a == .str and b == .num) return NumberBuiltin.toNumber(a) == b.num;
        if (comptime feat.bigint) {
            if (isBig(a) and b == .num) return bigEqNum(a.collection.data.bigint.?, b.num);
            if (a == .num and isBig(b)) return bigEqNum(b.collection.data.bigint.?, a.num);
            if (isBig(a) and b == .str) return bigEqStr(a.collection.data.bigint.?, b.str.bytes);
            if (a == .str and isBig(b)) return bigEqStr(b.collection.data.bigint.?, a.str.bytes);
        }
        return false;
    }

    fn looseEqual(a: V, b: V) bool {
        defer a.drop();
        defer b.drop();
        return looseEqBorrowed(a, b);
    }

    fn lookupAccessor(self: *Collection, prefix: []const u8, name: []const u8) ?*V {
        if (self.kind != .object or !self.has_accessor) return null;
        var i: usize = 0;
        while (i < self.items.len) : (i += 2) {
            if (self.items[i] != .str) continue;
            const s = self.items[i].str.bytes;
            if (s.len == prefix.len + name.len and std.mem.startsWith(u8, s, prefix) and eq(u8, s[prefix.len..], name)) {
                return &self.items[i + 1];
            }
        }
        return null;
    }

    fn isErrorHiddenKey(c: *const Collection, k: []const u8) bool {
        if (!c.is_error) return false;
        if (eq(u8, k, "message") or eq(u8, k, "cause") or eq(u8, k, "errors") or eq(u8, k, "stack")) return true;
        return c.class_id == null and eq(u8, k, "name");
    }

    fn builtinErrorName(c: *const Collection) ?[]const u8 {
        var cursor = c.class_id;
        while (cursor) |id| : (cursor = Class.table[id].parent) {
            if (Class.table[id].builtin_error) |bn| return bn;
        }
        return null;
    }

    fn ownKeyName(raw: []const u8) ?[]const u8 {
        if (raw.len >= 3 and raw[0] == 0 and (raw[1] == 'g' or raw[1] == 's') and raw[2] == ':') return raw[3..];
        if (raw.len > 0 and raw[0] == 0) return null;
        return raw;
    }

    fn hasOwnPublic(self: *Collection, name: []const u8) bool {
        if (name.len > 0 and name[0] == 0) return false;
        return self.lookup(name) != null or lookupAccessor(self, "\x00g:", name) != null or lookupAccessor(self, "\x00s:", name) != null;
    }

    fn readOwnProp(base: V, key: []const u8) ?V {
        const self = base.collection;
        if (self.lookup(key)) |slot| return slot.read();
        if (lookupAccessor(self, "\x00g:", key)) |g| {
            if (g.* == .callable) {
                const guard = base.read();
                defer guard.drop();
                const gf = CallableProps.rehydrateOwner(g.*, base);
                defer gf.drop();
                return gf.callable.callWithReceiver(base, &.{});
            }
            return .undef;
        }
        if (lookupAccessor(self, "\x00s:", key) != null) return .undef;
        return null;
    }

    fn removeRawKey(self: *Collection, raw_key: []const u8) bool {
        if (self.isDense()) self.ensurePairs();
        var i: usize = 0;
        while (i < self.items.len) : (i += 2) {
            if (self.items[i] == .str and eq(u8, self.items[i].str.bytes, raw_key)) {
                self.removePairAt(i);
                return true;
            }
        }
        return false;
    }

    fn removeSymbolKey(self: *Collection, sym_id: u64) bool {
        if (comptime !feat.symbol) return false;
        if (self.isDense()) return false;
        var i: usize = 0;
        while (i < self.items.len) : (i += 2) {
            if (self.items[i] == .collection and self.items[i].collection.kind == .symbol and self.items[i].collection.data.symbol.?.id == sym_id) {
                self.removePairAt(i);
                return true;
            }
        }
        return false;
    }

    fn removePrefixedKey(self: *Collection, prefix: []const u8, name: []const u8) bool {
        if (!self.has_accessor) return false;
        var i: usize = 0;
        while (i < self.items.len) : (i += 2) {
            if (self.items[i] != .str) continue;
            const s = self.items[i].str.bytes;
            if (s.len == prefix.len + name.len and std.mem.startsWith(u8, s, prefix) and eq(u8, s[prefix.len..], name)) {
                self.removePairAt(i);
                return true;
            }
        }
        return false;
    }

    fn deleteProp(base: V, key: V) V {
        if (!use_arc) fail("property writes require ARC");
        defer base.drop();
        defer key.drop();
        if (base == .nil or base == .undef) {
            return Flow.throwError("TypeError", "Cannot convert undefined or null to object");
        }
        if (base == .str) {
            var buf: [64]u8 = undefined;
            const k = Collection.property(key, &buf);
            if (eq(u8, k, "length")) return Flow.throwError("TypeError", "Cannot delete property 'length' of string");
            if (Objects.arrayIndex(k)) |idx| {
                const len = std.unicode.calcUtf16LeLen(base.str.bytes) catch fail("invalid UTF-8");
                if (idx < len) return Flow.throwError("TypeError", "Cannot delete index property of string");
            }
            return boolean(true);
        }
        if (base == .callable) {
            const p = CallableProps.getProps(base.callable) orelse return boolean(true);
            return deleteProp(.{ .collection = p.read().collection }, key.read());
        }
        if (base != .collection) return boolean(true);
        const self = base.collection;
        if (comptime feat.proxy) if (self.kind == .proxy) {
            if (!ProxyOps.trapDeleteProperty(base, key)) {
                return if (pending != null) .undef else Flow.throwError("TypeError", "'deleteProperty' on proxy: trap returned falsish");
            }
            return boolean(true);
        };
        if (self.kind == .array) {
            var buf: [64]u8 = undefined;
            const k = Collection.property(key, &buf);
            if (eq(u8, k, "length")) return Flow.throwError("TypeError", "Cannot delete property 'length' of array");
            if (Objects.arrayIndex(k)) |idx| {
                if (idx < self.items.len) fail("delete on array elements is not supported");
            }
            return boolean(true);
        }
        if (self.kind != .object) {
            if (CallableProps.canHaveExpando(self.kind)) if (self.props) |p| return deleteProp(.{ .collection = p.read().collection }, key.read());
            return boolean(true);
        }
        if (comptime feat.symbol) if (key == .collection and key.collection.kind == .symbol) {
            const sym_id = key.collection.data.symbol.?.id;
            if (self.lookupSymbol(sym_id) != null and (self.is_frozen or self.is_sealed)) {
                return Flow.throwError("TypeError", "Cannot delete property of frozen or sealed object");
            }
            _ = removeSymbolKey(self, sym_id);
            return boolean(true);
        };
        var buf: [64]u8 = undefined;
        const prop = Collection.property(key, &buf);
        if (prop.len > 0 and prop[0] == 0) return boolean(true);
        if (hasOwnPublic(self, prop) and (self.is_frozen or self.is_sealed)) {
            return Flow.throwError("TypeError", "Cannot delete property of frozen or sealed object");
        }
        if (self.isDense()) self.ensurePairs();
        _ = removeRawKey(self, prop);
        _ = removePrefixedKey(self, "\x00g:", prop);
        _ = removePrefixedKey(self, "\x00s:", prop);
        return boolean(true);
    }

    fn hasProp(key: V, base: V) V {
        defer key.drop();
        defer base.drop();
        if (base != .collection and base != .callable) {
            return Flow.throwError("TypeError", "Cannot use 'in' operator to search in non-object");
        }
        if (comptime feat.proxy) if (ProxyOps.isProxy(base)) {
            const found = ProxyOps.trapHas(base, key);
            return if (pending != null) .undef else boolean(found);
        };
        if (base == .collection) {
            const k = base.collection.kind;
            if ((comptime feat.bigint) and k == .bigint) return Flow.throwError("TypeError", "Cannot use 'in' operator to search in bigint");
            if ((comptime feat.symbol) and k == .symbol) return Flow.throwError("TypeError", "Cannot use 'in' operator to search in symbol");
        }
        if (comptime feat.symbol) if (key == .collection and key.collection.kind == .symbol) {
            const sid = key.collection.data.symbol.?.id;
            if (base == .callable) {
                const p = CallableProps.getProps(base.callable) orelse return boolean(false);
                return boolean(p.lookupSymbol(sid) != null or CallableProps.lookupProtoSymbol(p, sid) != null);
            }
            if (base == .collection) {
                const c = base.collection;
                if (sid == SymbolRuntime.ITERATOR_ID and switch (c.kind) {
                    .array, .map, .set, .iterator, .bytes, .typed_array, .search_params, .headers, .form_data, .mime_params => true,
                    else => false,
                }) return boolean(true);
                if (c.kind == .object) return boolean(c.lookupSymbol(sid) != null or CallableProps.lookupProtoSymbol(c, sid) != null);
                if (c.props) |pr| return boolean(pr.lookupSymbol(sid) != null);
            }
            return boolean(false);
        };
        var buf: [64]u8 = undefined;
        const prop = Collection.property(key, &buf);
        if (prop.len > 0 and prop[0] == 0) return boolean(false);
        if (base == .callable) {
            if (comptime feat.test_rt) if (eq(u8, prop, "mock") and NodeTestMock.getMockProp(base.callable) != null) return boolean(true);
            return boolean(CallableProps.hasCallableProp(base.callable, prop));
        }
        const c = base.collection;
        return switch (c.kind) {
            .array => boolean(eq(u8, prop, "length") or c.lookup(prop) != null or (if (c.props) |p| hasOwnPublic(p, prop) else false) or ((if (c.arrayExtras()) |ex| ex.match_index != null else false) and (eq(u8, prop, "index") or eq(u8, prop, "input") or eq(u8, prop, "groups")))),
            .object => blk: {
                if (hasOwnPublic(c, prop)) break :blk boolean(true);
                if (c.class_id) |cid| {
                    var cursor: ?usize = cid;
                    while (cursor) |id| : (cursor = Class.table[id].parent) {
                        if (c.is_class and id != cid) {
                            if (hasOwnPublic(globalSlot(id).collection, prop)) break :blk boolean(true);
                        }
                        if (!c.is_class and Class.table[id].builtin_error != null and eq(u8, prop, "name")) break :blk boolean(true);
                        if (c.is_class) {
                            if (Class.find(id, .static_method, prop) != null or Class.find(id, .static_getter, prop) != null or Class.find(id, .static_setter, prop) != null) break :blk boolean(true);
                        } else {
                            if (Class.find(id, .method, prop) != null or Class.find(id, .getter, prop) != null or Class.find(id, .setter, prop) != null) break :blk boolean(true);
                        }
                    }
                }
                if (CallableProps.hasProtoProp(c, prop)) break :blk boolean(true);
                break :blk boolean(false);
            },
            .map, .set => boolean(eq(u8, prop, "size")),
            .regexp => boolean(eq(u8, prop, "lastIndex") or eq(u8, prop, "source") or eq(u8, prop, "flags") or (if (c.props) |p| hasOwnPublic(p, prop) else false)),
            .bytes => if (comptime feat.binary) boolean(eq(u8, prop, "length") or eq(u8, prop, "byteLength") or eq(u8, prop, "byteOffset") or eq(u8, prop, "buffer") or (if (Objects.arrayIndex(prop)) |idx| idx < c.data.bytes.?.len else false)) else boolean(false),
            .typed_array => if (comptime feat.binary) boolean(eq(u8, prop, "length") or eq(u8, prop, "byteLength") or eq(u8, prop, "byteOffset") or eq(u8, prop, "buffer") or (if (Objects.arrayIndex(prop)) |idx| idx < c.data.typed_array.?.len else false)) else boolean(false),
            else => boolean(false),
        };
    }

    fn forInKeys(args: []const V) V {
        defer Builtins.release(args);
        const obj = Builtins.arg(args, 0);
        if (obj == .nil or obj == .undef) return Collection.make(true, &.{});
        const own = Objects.objectEnum(.keys, &.{obj.read()});
        if (pending != null) return own;
        const proto_owner: ?*Collection = if (obj == .collection and obj.collection.kind == .object)
            obj.collection
        else if (obj == .callable)
            CallableProps.getProps(obj.callable)
        else
            null;
        if (proto_owner) |po| if (po.lookup("\x00proto") != null) {
            var out: std.ArrayList(V) = .empty;
            defer out.deinit(allocator);
            for (own.collection.items) |it| out.append(allocator, it.read()) catch @panic("out of memory");
            own.drop();
            CallableProps.appendProtoKeys(po, &out);
            return Collection.make(true, out.items);
        };
        return own;
    }

    fn defineOwn(base: V, key: V, value: V) void {
        defer key.drop();
        if (base != .collection or (base.collection.kind != .object and base.collection.kind != .array)) fail("expected plain object or instance");
        const self = base.collection;
        const stored = CallableProps.detachOwnerClosure(self, value) orelse value;
        CollectionOps.checkCycle(self, stored);
        if (self.kind == .array) {
            if (comptime feat.symbol) if (key == .collection and key.collection.kind == .symbol) {
                const props = CallableProps.ensureExpando(self);
                if (props.lookupSymbol(key.collection.data.symbol.?.id)) |dest| return dest.replace(stored);
                props.appendPair(key.read(), stored);
                return;
            };
            var abuf: [64]u8 = undefined;
            const aprop = Collection.property(key, &abuf);
            if (eq(u8, aprop, "length") or Objects.arrayIndex(aprop) != null) return ShapeTable.defineArrayProp(self, aprop, stored);
            const props = CallableProps.ensureExpando(self);
            if (props.lookup(aprop)) |dest| return dest.replace(stored);
            props.appendPair(Objects.keyString(key), stored);
            return;
        }
        if (comptime feat.symbol) if (key == .collection and key.collection.kind == .symbol) {
            if (self.lookupSymbol(key.collection.data.symbol.?.id)) |dest| return dest.replace(stored);
            self.appendPair(key.read(), stored);
            return;
        };
        var buf: [64]u8 = undefined;
        const prop = Collection.property(key, &buf);
        if (self.lookup(prop)) |dest| return dest.replace(stored);
        self.appendPair(Objects.keyString(key), stored);
    }

    fn hasBrand(slot: usize, is_static: bool, base: V) bool {
        if (base != .collection or (base.collection.kind != .object and base.collection.kind != .array)) return false;
        if (is_static) return base.collection.is_class and base.collection.class_id == slot;
        return !base.collection.is_class and Class.hasClass(base.collection.class_id, slot);
    }

    fn lookupPrivSlot(c: *Collection, mangled: []const u8) ?*V {
        return if (c.kind == .array) (if (c.props) |p| p.lookup(mangled) else null) else c.lookup(mangled);
    }

    fn hasPriv(slot: usize, is_static: bool, base: V) V {
        defer base.drop();
        if (base != .collection and base != .callable) {
            return Flow.throwError("TypeError", "Cannot use 'in' operator to search in non-object");
        }
        return boolean(hasBrand(slot, is_static, base));
    }

    fn getPriv(slot: usize, is_static: bool, base: V, mangled: []const u8) V {
        defer base.drop();
        if (!hasBrand(slot, is_static, base)) {
            return Flow.throwError("TypeError", "Cannot read private member from an object whose class did not declare it");
        }
        if (lookupPrivSlot(base.collection, mangled)) |sl| return CallableProps.rehydrateOwner(sl.*, base);
        const gk: Class.Kind = if (is_static) .static_getter else .getter;
        if (Class.find(slot, gk, mangled)) |m| return m.code(.{ .receiver = base, .args = &.{} });
        const sk: Class.Kind = if (is_static) .static_setter else .setter;
        if (Class.find(slot, sk, mangled) != null) {
            return Flow.throwError("TypeError", "Private accessor was defined without a getter");
        }
        return Flow.throwError("TypeError", "Cannot read private member from an object whose class did not declare it");
    }

    fn setPriv(slot: usize, is_static: bool, base: V, mangled: []const u8, value: V) void {
        if (!use_arc) @compileError("property writes require ARC");
        defer base.drop();
        if (!hasBrand(slot, is_static, base)) {
            value.drop();
            _ = Flow.throwError("TypeError", "Cannot write private member to an object whose class did not declare it");
            return;
        }
        const sk: Class.Kind = if (is_static) .static_setter else .setter;
        if (Class.find(slot, sk, mangled)) |m| {
            m.code(.{ .receiver = base, .args = &.{value} }).drop();
            return;
        }
        const gk: Class.Kind = if (is_static) .static_getter else .getter;
        if (Class.find(slot, gk, mangled) != null) {
            value.drop();
            _ = Flow.throwError("TypeError", "Private accessor was defined without a setter");
            return;
        }
        const mk: Class.Kind = if (is_static) .static_method else .method;
        if (Class.find(slot, mk, mangled) != null) {
            value.drop();
            _ = Flow.throwError("TypeError", "Private method is not writable");
            return;
        }
        defineOwn(base, str(mangled), value);
    }

    fn stepPriv(slot: usize, is_static: bool, base: V, mangled: []const u8, inc: bool, prefix: bool) V {
        if (!use_arc) @compileError("property writes require ARC");
        defer base.drop();
        if (!hasBrand(slot, is_static, base)) {
            return Flow.throwError("TypeError", "Cannot write private member to an object whose class did not declare it");
        }
        if (lookupPrivSlot(base.collection, mangled)) |sl| return V.step(sl, inc, prefix);
        const cur = getPriv(slot, is_static, base.read(), mangled);
        if (pending != null) {
            cur.drop();
            return .undef;
        }
        const old_n = cur.number();
        const next_v = num(if (inc) old_n + 1 else old_n - 1);
        setPriv(slot, is_static, base.read(), mangled, next_v);
        if (pending != null) return .undef;
        return if (prefix) next_v else num(old_n);
    }

    fn callPriv(slot: usize, is_static: bool, base: V, mangled: []const u8, args: []const V) V {
        defer base.drop();
        if (!hasBrand(slot, is_static, base)) {
            Builtins.release(args);
            return Flow.throwError("TypeError", "Cannot read private member from an object whose class did not declare it");
        }
        const mk: Class.Kind = if (is_static) .static_method else .method;
        if (Class.find(slot, mk, mangled)) |m| return m.code(.{ .receiver = base, .args = args });
        if (lookupPrivSlot(base.collection, mangled)) |sl| {
            const fn_v = CallableProps.rehydrateOwner(sl.*, base);
            defer fn_v.drop();
            if (fn_v == .callable) return fn_v.callable.callWithReceiver(base, args);
        }
        Builtins.release(args);
        return Flow.throwError("TypeError", "Private member is not callable");
    }

    fn initBuiltinError(err_name: []const u8, receiver: V, args: []const V) void {
        if (comptime feat.events) if (eq(u8, err_name, "EventEmitter")) {
            if (!use_arc) fail("EventEmitter requires ARC");
            defineOwn(receiver, str("\x00ee"), NodeEvents.emitterNew(args));
            return;
        };
        if (comptime feat.als_diag) if (eq(u8, err_name, "AsyncResource")) {
            if (!use_arc) fail("node:async_hooks requires ARC");
            AsyncResourceOps.initSubclass(receiver, args);
            return;
        };
        defer Builtins.release(args);
        receiver.collection.is_error = true;
        const is_agg = eq(u8, err_name, "AggregateError");
        const is_sup = eq(u8, err_name, "SuppressedError");
        if (is_agg) {
            const errors_src = Builtins.arg(args, 0);
            if (!Iterator.canIterate(errors_src)) {
                _ = Flow.throwError("TypeError", "AggregateError errors is not iterable");
                return;
            }
            var pack: Pack = .{};
            defer pack.free();
            var iter = Iterator.initBorrowed(errors_src);
            defer iter.deinit();
            while (iter.next()) |item| pack.add(item);
            defineOwn(receiver, str("errors"), Collection.make(true, pack.values.items));
        } else if (is_sup) {
            defineOwn(receiver, str("error"), Builtins.arg(args, 0).read());
            defineOwn(receiver, str("suppressed"), Builtins.arg(args, 1).read());
        }
        const msg_v = Builtins.arg(args, if (is_sup) 2 else if (is_agg) 1 else 0);
        const opt_v = Builtins.arg(args, if (is_sup) 3 else if (is_agg) 2 else 1);
        const text = if (msg_v == .undef) str("") else if (msg_v == .str) msg_v.read() else plus(str(""), msg_v.read());
        defineOwn(receiver, str("message"), text);
        if (!is_sup and opt_v == .collection and opt_v.collection.kind == .object) {
            if (opt_v.collection.lookup("cause")) |cslot| defineOwn(receiver, str("cause"), cslot.read());
        }
        CallStack.attach(receiver.collection);
    }

    fn errorCtorCall(args: []const V) V {
        const name_v = if (args.len > 0 and args[0] == .str) args[0].read() else str("Error");
        const err_name = name_v.str.bytes;
        const rest = if (args.len > 2) args[2..] else &.{};
        defer {
            name_v.drop();
            if (args.len > 0) args[0].drop();
            if (args.len > 1) args[1].drop();
        }
        const fresh = Collection.make(false, &.{});
        defineOwn(fresh, str("name"), name_v.read());
        initBuiltinError(err_name, fresh, rest);
        if (pending != null) {
            fresh.drop();
            return .undef;
        }
        return fresh;
    }
};
