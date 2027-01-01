// Core JS language ops: loose equality, in, delete, for..in, accessors, Error subclassing.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const BigIntObj = _zls.BigIntObj;
const Builtins = _zls.Builtins;
const CallableProps = _zls.CallableProps;
const Class = _zls.Class;
const Collection = _zls.Collection;
const CollectionOps = _zls.CollectionOps;
const Flow = _zls.Flow;
const LangPrivError = _zls.LangPrivError;
const NodeTestMock = _zls.NodeTestMock;
const NumberBuiltin = _zls.NumberBuiltin;
const Objects = _zls.Objects;
const ProxyOps = _zls.ProxyOps;
const ShapeTable = _zls.ShapeTable;
const SymbolRuntime = _zls.SymbolRuntime;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const globalSlot = _zls.globalSlot;
const num = _zls.num;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const LangOps = struct {
    const eq = std.mem.eql;

    fn isBig(v: V) bool {
        if (comptime !feat.bigint) return false;
        return v.isCol() and v.asCol().kind == .bigint;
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
        if (std.meta.activeTag(a.view()) == std.meta.activeTag(b.view())) return V.same(a, b);
        if ((a.isNil() and b.isUndef()) or (a.isUndef() and b.isNil())) return true;

        if (a.isBool()) {
            const an: f64 = if (a.asBool()) 1 else 0;
            return looseEqBorrowed(num(an), b);
        }

        if (b.isBool()) {
            const bn: f64 = if (b.asBool()) 1 else 0;
            return looseEqBorrowed(a, num(bn));
        }
        if (a.isNum() and b.isStr()) return a.asNum() == NumberBuiltin.toNumber(b);
        if (a.isStr() and b.isNum()) return NumberBuiltin.toNumber(a) == b.asNum();
        if (comptime feat.bigint) {
            if (isBig(a) and b.isNum()) return bigEqNum(a.asCol().data.bigint.?, b.asNum());
            if (a.isNum() and isBig(b)) return bigEqNum(b.asCol().data.bigint.?, a.asNum());
            if (isBig(a) and b.isStr()) {
                return bigEqStr(a.asCol().data.bigint.?, b.asStr().bytes);
            }
            if (a.isStr() and isBig(b)) {
                return bigEqStr(b.asCol().data.bigint.?, a.asStr().bytes);
            }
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
            if (!self.items[i].isStr()) continue;
            const s = self.items[i].asStr().bytes;
            if (s.len == prefix.len + name.len and
                std.mem.startsWith(u8, s, prefix) and
                eq(u8, s[prefix.len..], name))
            {
                return &self.items[i + 1];
            }
        }
        return null;
    }

    fn isErrorHiddenKey(c: *const Collection, k: []const u8) bool {
        if (!c.is_error) return false;
        if (eq(u8, k, "message") or eq(u8, k, "cause") or eq(u8, k, "errors") or eq(u8, k, "stack")) {
            return true;
        }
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
        if (raw.len >= 3 and raw[0] == 0 and (raw[1] == 'g' or raw[1] == 's') and raw[2] == ':') {
            return raw[3..];
        }
        if (raw.len > 0 and raw[0] == 0) return null;
        return raw;
    }

    fn hasOwnPublic(self: *Collection, name: []const u8) bool {
        if (name.len > 0 and name[0] == 0) return false;

        return self.lookup(name) != null or
            lookupAccessor(self, "\x00g:", name) != null or
            lookupAccessor(self, "\x00s:", name) != null;
    }

    fn readOwnProp(base: V, key: []const u8) ?V {
        const self = base.asCol();
        if (self.lookup(key)) |slot| return slot.read();
        if (lookupAccessor(self, "\x00g:", key)) |g| {
            if (g.isCall()) {
                const guard = base.read();
                defer guard.drop();
                const gf = CallableProps.rehydrateOwner(g.*, base);
                defer gf.drop();
                return gf.asCall().callWithReceiver(base, &.{});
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
            if (self.items[i].isStr() and eq(u8, self.items[i].asStr().bytes, raw_key)) {
                self.removePairAt(i);
                return true;
            }
        }
        return false;
    }

    fn removeSymbolKey(self: *Collection, sym_id: u64) bool {
        if (comptime !feat.symbol) return false;
        if (!self.isDense()) {
            var i: usize = 0;
            while (i < self.items.len) : (i += 2) {
                const k = self.items[i];
                if (k.isCol() and
                    k.asCol().kind == .symbol and
                    k.asCol().data.symbol.?.id == sym_id)
                {
                    self.removePairAt(i);
                    return true;
                }
            }
        }

        if (self.props) |pr| {
            return removeSymbolKey(pr, sym_id);
        }
        return false;
    }

    fn removePrefixedKey(self: *Collection, prefix: []const u8, name: []const u8) bool {
        if (!self.has_accessor) return false;
        var i: usize = 0;
        while (i < self.items.len) : (i += 2) {
            if (!self.items[i].isStr()) continue;
            const s = self.items[i].asStr().bytes;
            if (s.len == prefix.len + name.len and
                std.mem.startsWith(u8, s, prefix) and
                eq(u8, s[prefix.len..], name))
            {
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
        if (base.isNil() or base.isUndef()) {
            return Flow.throwError("TypeError", "Cannot convert undefined or null to object");
        }
        if (base.isStr()) {
            var buf: [64]u8 = undefined;
            const k = Collection.property(key, &buf);
            if (eq(u8, k, "length")) {
                return Flow.throwError("TypeError", "Cannot delete property 'length' of string");
            }
            if (Objects.arrayIndex(k)) |idx| {
                const len = std.unicode.calcUtf16LeLen(base.asStr().bytes) catch fail("invalid UTF-8");
                if (idx < len) {
                    return Flow.throwError("TypeError", "Cannot delete index property of string");
                }
            }
            return boolean(true);
        }
        if (base.isCall()) {
            const p = CallableProps.getProps(base.asCall()) orelse return boolean(true);
            return deleteProp(V.makeCol(p.read().asCol()), key.read());
        }
        if (!base.isCol()) return boolean(true);
        const self = base.asCol();
        if (comptime feat.proxy) {
            if (self.kind == .proxy) {
                if (!ProxyOps.trapDeleteProperty(base, key)) {
                    if (pending != null) {
                        return .undef;
                    }
                    return Flow.throwError(
                        "TypeError",
                        "'deleteProperty' on proxy: trap returned falsish",
                    );
                }
                return boolean(true);
            }
        }
        if (self.kind == .array) {
            var buf: [64]u8 = undefined;
            const k = Collection.property(key, &buf);
            if (eq(u8, k, "length")) {
                return Flow.throwError("TypeError", "Cannot delete property 'length' of array");
            }
            if (Objects.arrayIndex(k)) |idx| {
                if (idx < self.items.len) fail("delete on array elements is not supported");
            }
            return boolean(true);
        }
        if (self.kind != .object) {
            if (CallableProps.canHaveExpando(self.kind)) {
                if (self.props) |p| return deleteProp(V.makeCol(p.read().asCol()), key.read());
            }
            return boolean(true);
        }
        if (comptime feat.symbol) {
            if (key.isCol() and key.asCol().kind == .symbol) {
                const sym_id = key.asCol().data.symbol.?.id;
                if (self.lookupSymbol(sym_id) != null and (self.is_frozen or self.is_sealed)) {
                    return Flow.throwError("TypeError", "Cannot delete property of frozen or sealed object");
                }
                _ = removeSymbolKey(self, sym_id);
                return boolean(true);
            }
        }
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
        if (!base.isCol() and !base.isCall()) {
            return Flow.throwError("TypeError", "Cannot use 'in' operator to search in non-object");
        }
        if (comptime feat.proxy) {
            if (ProxyOps.isProxy(base)) {
                const found = ProxyOps.trapHas(base, key);
                if (pending != null) {
                    return .undef;
                }
                return boolean(found);
            }
        }
        if (base.isCol()) {
            const k = base.asCol().kind;
            if ((comptime feat.bigint) and k == .bigint) {
                return Flow.throwError("TypeError", "Cannot use 'in' operator to search in bigint");
            }
            if ((comptime feat.symbol) and k == .symbol) {
                return Flow.throwError("TypeError", "Cannot use 'in' operator to search in symbol");
            }
        }
        if (comptime feat.symbol) {
            if (key.isCol() and key.asCol().kind == .symbol) {
                const sid = key.asCol().data.symbol.?.id;
                if (base.isCall()) {
                    const p = CallableProps.getProps(base.asCall()) orelse return boolean(false);
                    return boolean(
                        p.lookupSymbol(sid) != null or
                            CallableProps.lookupProtoSymbol(p, sid) != null,
                    );
                }
                if (base.isCol()) {
                    const c = base.asCol();
                    if (sid == SymbolRuntime.ITERATOR_ID and switch (c.kind) {
                        .array,
                        .map,
                        .set,
                        .iterator,
                        .bytes,
                        .typed_array,
                        .search_params,
                        .headers,
                        .form_data,
                        .mime_params,
                        => true,
                        else => false,
                    }) return boolean(true);
                    if (c.kind == .object) {
                        return boolean(
                            c.lookupSymbol(sid) != null or
                                CallableProps.lookupProtoSymbol(c, sid) != null,
                        );
                    }
                    if (c.props) |pr| return boolean(pr.lookupSymbol(sid) != null);
                }
                return boolean(false);
            }
        }
        var buf: [64]u8 = undefined;
        const prop = Collection.property(key, &buf);
        if (prop.len > 0 and prop[0] == 0) return boolean(false);
        if (base.isCall()) {
            if (comptime feat.test_rt) {
                if (eq(u8, prop, "mock") and NodeTestMock.getMockProp(base.asCall()) != null) {
                    return boolean(true);
                }
            }
            return boolean(CallableProps.hasCallableProp(base.asCall(), prop));
        }
        const c = base.asCol();
        return switch (c.kind) {
            .array => blk: {
                if (eq(u8, prop, "length") or c.lookup(prop) != null) break :blk boolean(true);
                if (c.props) |p| {
                    if (hasOwnPublic(p, prop)) break :blk boolean(true);
                }
                if (c.arrayExtras()) |ex| {
                    const is_m = eq(u8, prop, "index") or eq(u8, prop, "input") or eq(u8, prop, "groups");
                    if (ex.match_index != null and is_m) break :blk boolean(true);
                }
                break :blk boolean(false);
            },
            .object => blk: {
                if (hasOwnPublic(c, prop)) break :blk boolean(true);
                if (c.class_id) |cid| {
                    var cursor: ?usize = cid;
                    while (cursor) |id| : (cursor = Class.table[id].parent) {
                        if (c.is_class and id != cid) {
                            if (hasOwnPublic(globalSlot(id).asCol(), prop)) {
                                break :blk boolean(true);
                            }
                        }
                        if (!c.is_class and Class.table[id].builtin_error != null and eq(u8, prop, "name")) {
                            break :blk boolean(true);
                        }
                        if (c.is_class) {
                            const found = Class.find(id, .static_method, prop) != null or
                                Class.find(id, .static_getter, prop) != null or
                                Class.find(id, .static_setter, prop) != null;
                            if (found) {
                                break :blk boolean(true);
                            }
                        } else {
                            const found = Class.find(id, .method, prop) != null or
                                Class.find(id, .getter, prop) != null or
                                Class.find(id, .setter, prop) != null;
                            if (found) {
                                break :blk boolean(true);
                            }
                        }
                    }
                }

                if (CallableProps.hasProtoProp(c, prop)) break :blk boolean(true);
                break :blk boolean(false);
            },
            .map, .set => boolean(eq(u8, prop, "size")),
            .regexp => blk: {
                if (eq(u8, prop, "lastIndex") or eq(u8, prop, "source") or eq(u8, prop, "flags")) {
                    break :blk boolean(true);
                }
                if (c.props) |p| break :blk boolean(hasOwnPublic(p, prop));
                break :blk boolean(false);
            },
            .bytes => blk: {
                if (comptime !feat.binary) break :blk boolean(false);
                const is_m = eq(u8, prop, "length") or eq(u8, prop, "byteLength") or
                    eq(u8, prop, "byteOffset") or eq(u8, prop, "buffer");
                if (is_m) break :blk boolean(true);
                if (Objects.arrayIndex(prop)) |idx| break :blk boolean(idx < c.data.bytes.?.len);
                break :blk boolean(false);
            },
            .typed_array => blk: {
                if (comptime !feat.binary) break :blk boolean(false);
                const is_m = eq(u8, prop, "length") or eq(u8, prop, "byteLength") or
                    eq(u8, prop, "byteOffset") or eq(u8, prop, "buffer");
                if (is_m) break :blk boolean(true);
                if (Objects.arrayIndex(prop)) |idx| break :blk boolean(idx < c.data.typed_array.?.len);
                break :blk boolean(false);
            },
            else => boolean(false),
        };
    }

    fn forInKeys(args: []const V) V {
        defer Builtins.release(args);
        const obj = Builtins.arg(args, 0);
        if (obj.isNil() or obj.isUndef()) return Collection.make(true, &.{});
        const own = Objects.objectEnum(.keys, &.{obj.read()});
        if (pending != null) return own;
        const proto_owner: ?*Collection = if (obj.isCol() and obj.asCol().kind == .object)
            obj.asCol()
        else if (obj.isCall())
            CallableProps.getProps(obj.asCall())
        else
            null;
        if (proto_owner) |po| {
            if (po.lookup("\x00proto") != null) {
                var out: std.ArrayList(V) = .empty;
                defer out.deinit(allocator);
                for (own.asCol().items) |it| out.append(allocator, it.read()) catch @panic("out of memory");
                own.drop();
                CallableProps.appendProtoKeys(po, &out);
                return Collection.make(true, out.items);
            }
        }

        return own;
    }

    fn defineOwn(base: V, key: V, value: V) void {
        defer key.drop();
        if (!base.isCol() or (base.asCol().kind != .object and base.asCol().kind != .array)) {
            fail("expected plain object or instance");
        }

        const self = base.asCol();
        const stored = CallableProps.detachOwnerClosure(self, value) orelse value;
        CollectionOps.checkCycle(self, stored);
        if (self.kind == .array) {
            if (comptime feat.symbol) {
                if (key.isCol() and key.asCol().kind == .symbol) {
                    const props = CallableProps.ensureExpando(self);
                    if (props.lookupSymbol(key.asCol().data.symbol.?.id)) |dest| {
                        return dest.replace(stored);
                    }
                    props.appendPair(key.read(), stored);
                    return;
                }
            }

            var abuf: [64]u8 = undefined;
            const aprop = Collection.property(key, &abuf);
            if (eq(u8, aprop, "length") or Objects.arrayIndex(aprop) != null) {
                return ShapeTable.defineArrayProp(self, aprop, stored);
            }

            const props = CallableProps.ensureExpando(self);
            if (props.lookup(aprop)) |dest| return dest.replace(stored);
            props.appendPair(Objects.keyString(key), stored);
            return;
        }

        if (comptime feat.symbol) {
            if (key.isCol() and key.asCol().kind == .symbol) {
                if (self.lookupSymbol(key.asCol().data.symbol.?.id)) |dest| {
                    return dest.replace(stored);
                }
                self.appendPair(key.read(), stored);
                return;
            }
        }

        var buf: [64]u8 = undefined;
        const prop = Collection.property(key, &buf);
        if (self.lookup(prop)) |dest| return dest.replace(stored);
        self.appendPair(Objects.keyString(key), stored);
    }

    const hasBrand = LangPrivError.hasBrand;
    const lookupPrivSlot = LangPrivError.lookupPrivSlot;
    const hasPriv = LangPrivError.hasPriv;
    const getPriv = LangPrivError.getPriv;
    const setPriv = LangPrivError.setPriv;
    const stepPriv = LangPrivError.stepPriv;
    const callPriv = LangPrivError.callPriv;
    const initBuiltinError = LangPrivError.initBuiltinError;
    const errorCtorCall = LangPrivError.errorCtorCall;
};
