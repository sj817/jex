// Function-as-object properties, ES5 prototype constructors, prototype-chain lookup, and host expando props.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const CallableProps = _zls.CallableProps;
const Collection = _zls.Collection;
const CollectionOps = _zls.CollectionOps;
const Es2025Extra = _zls.Es2025Extra;
const Flow = _zls.Flow;
const FnOwnerDetach = _zls.FnOwnerDetach;
const LangOps = _zls.LangOps;
const Objects = _zls.Objects;
const Pack = _zls.Pack;
const ProtoSlackIC = _zls.ProtoSlackIC;
const ProxyOps = _zls.ProxyOps;
const V = _zls.V;
const boolean = _zls.boolean;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end
pub const FnProtoLookup = struct {
    const eq = std.mem.eql;
    const getProps = CallableProps.getProps;
    const callGetterVal = CallableProps.callGetterVal;
    const ensurePrototype = CallableProps.ensurePrototype;
    const rehydrateOwner = FnOwnerDetach.rehydrateOwner;

    fn nextProto(cur: *Collection) ?*Collection {
        if (!cur.has_proto) return null;
        const pslot = cur.lookup("\x00proto") orelse return ProtoSlackIC.getProto(cur);
        if (pslot.*.isCol()) {
            const kind = pslot.asCol().kind;
            if (kind == .object or ((comptime feat.proxy) and kind == .proxy)) {
                return pslot.asCol();
            }
        }
        if (pslot.*.isCall()) return getProps(pslot.asCall());
        return null;
    }

    fn lookupProtoSlot(obj: *Collection, key: []const u8) ?*V {
        if (key.len > 0 and key[0] == 0) return null;
        var cur = nextProto(obj);
        var depth: usize = 0;
        while (cur) |p| : (depth += 1) {
            if (depth >= 32) return null;
            p.inline_bucket |= ProtoSlackIC.PROTO_OBJ_BIT;
            if (p.lookup(key)) |sl| return sl;
            cur = nextProto(p);
        }

        return null;
    }

    fn lookupProtoSymbol(obj: *Collection, sym_id: u64) ?*V {
        var cur = nextProto(obj);
        var depth: usize = 0;
        while (cur) |p| : (depth += 1) {
            if (depth >= 32) return null;
            if (p.lookupSymbol(sym_id)) |sl| return sl;
            cur = nextProto(p);
        }

        return null;
    }

    fn lookupProtoProp(receiver: V, obj: *Collection, key: []const u8) ?V {
        if (key.len > 0 and key[0] == 0) return null;
        var cur = nextProto(obj);
        const first = cur orelse return null;
        if ((comptime feat.proxy) and first.kind == .proxy) {
            return ProxyOps.trapGet(V.makeCol(first), str(key), receiver);
        }
        if (ProtoSlackIC.lookupProtoHit(first.id, key)) |hv| return hv;

        var depth: usize = 0;
        while (cur) |p| : (depth += 1) {
            if (depth >= 32) return null;
            if ((comptime feat.proxy) and p.kind == .proxy) {
                return ProxyOps.trapGet(V.makeCol(p), str(key), receiver);
            }
            if (p.lookup(key)) |sl| {
                ProtoSlackIC.recordProtoHit(first.id, key, p, p.slotIndex(sl));
                return sl.read();
            }

            if (comptime feat.obj_extra) {
                if (p.has_weak and eq(u8, key, "constructor")) {
                    if (Es2025Extra.lookupWeakCtor(p.id)) |wc| return wc;
                }
            }
            if (LangOps.lookupAccessor(p, "\x00g:", key)) |g| {
                return CollectionOps.callGetter(receiver, g);
            }
            if (LangOps.lookupAccessor(p, "\x00s:", key) != null) return .undef;
            cur = nextProto(p);
        }
        return null;
    }

    fn trySetProtoAccessor(receiver: V, obj: *Collection, key: []const u8, value: V) bool {
        if (key.len > 0 and key[0] == 0) return false;
        var cur = nextProto(obj);
        var depth: usize = 0;
        while (cur) |p| : (depth += 1) {
            if (depth >= 32) return false;
            if (p.lookup(key) != null) return false;
            if (LangOps.lookupAccessor(p, "\x00s:", key)) |s| {
                CollectionOps.callSetter(receiver, s, value);
                return true;
            }
            if (LangOps.lookupAccessor(p, "\x00g:", key) != null) {
                value.drop();
                _ = Flow.throwError("TypeError", "Cannot set property which has only a getter");
                return true;
            }
            cur = nextProto(p);
        }
        return false;
    }

    fn hasProtoProp(obj: *Collection, prop: []const u8) bool {
        if (prop.len > 0 and prop[0] == 0) return false;
        var cur = nextProto(obj);
        var depth: usize = 0;
        while (cur) |p| : (depth += 1) {
            if (depth >= 32) return false;
            if (LangOps.hasOwnPublic(p, prop)) return true;
            cur = nextProto(p);
        }
        return false;
    }

    fn lookupCallableSlot(c: Callable, name: []const u8) ?*V {
        const p = getProps(c) orelse return null;
        if (p.lookup(name)) |sl| return sl;
        return lookupProtoSlot(p, name);
    }

    fn lookupExpandoProp(self: *Collection, key: []const u8) ?V {
        const p = self.props orelse return null;
        if (key.len > 0 and key[0] == 0) return null;
        const base = V.makeCol(self);
        if (p.lookup(key)) |sl| return rehydrateOwner(sl.*, base);
        if (LangOps.lookupAccessor(p, "\x00g:", key)) |g| return callGetterVal(base, g);
        if (LangOps.lookupAccessor(p, "\x00s:", key) != null) return .undef;
        return lookupProtoProp(base, p, key);
    }

    fn lookupExpandoMethod(self: *Collection, name: []const u8) ?*V {
        const p = self.props orelse return null;
        if (p.lookup(name)) |sl| return sl;
        return lookupProtoSlot(p, name);
    }

    fn hasCallableProp(c: Callable, prop: []const u8) bool {
        if (getProps(c)) |p| {
            if (LangOps.hasOwnPublic(p, prop) or hasProtoProp(p, prop)) return true;
        }
        return eq(u8, prop, "prototype") or eq(u8, prop, "length") or eq(u8, prop, "name") or
            eq(u8, prop, "call") or eq(u8, prop, "apply") or eq(u8, prop, "bind") or eq(u8, prop, "toString");
    }

    fn appendProtoKeys(obj: *Collection, out: *std.ArrayList(V)) void {
        var cur = nextProto(obj);
        var depth: usize = 0;
        while (cur) |p| : (depth += 1) {
            if (depth >= 32) return;
            const keys = Objects.ownVisibleKeys(p, p.is_error);
            defer allocator.free(keys);
            for (keys) |kv| {
                var dup = false;
                for (out.items) |ex| if (ex.isStr() and eq(u8, ex.asStr().bytes, kv.asStr().bytes)) {
                    dup = true;
                    break;
                };
                if (dup) {
                    kv.drop();
                } else {
                    out.append(allocator, kv) catch @panic("out of memory");
                }
            }
            cur = nextProto(p);
        }
    }

    fn getCallableOwnNames(c: Callable, include_symbols: bool, pack: *Pack) void {
        var has_len = false;
        var has_name = false;
        if (getProps(c)) |p| {
            const keys = Objects.ownVisibleKeys(p, false);
            defer allocator.free(keys);
            for (keys) |kv| {
                if (eq(u8, kv.asStr().bytes, "length")) has_len = true;
                if (eq(u8, kv.asStr().bytes, "name")) has_name = true;
                pack.add(kv);
            }
            if (include_symbols and !p.isDense() and (comptime feat.symbol)) {
                var si: usize = 0;
                while (si < p.items.len) : (si += 2) {
                    if (p.items[si].isCol() and p.items[si].asCol().kind == .symbol) {
                        pack.add(p.items[si].read());
                    }
                }
            }
        }
        if (!has_len) pack.add(str("length"));
        if (!has_name) pack.add(str("name"));
    }

    fn getCallableDesc(c: Callable, key: []const u8) V {
        if (getProps(c)) |p| {
            if (key.len > 0 and key[0] == 0) return .undef;
            const wr = !p.is_frozen;
            const cfg = !p.is_sealed and !p.is_frozen;
            if (p.lookup(key)) |sl| {
                const is_enum = !eq(u8, key, "prototype");
                const v = rehydrateOwner(sl.*, V.makeCall(c));
                return Collection.make(false, &.{
                    str("value"),
                    v,
                    str("writable"),
                    boolean(wr),
                    str("enumerable"),
                    boolean(is_enum),
                    str("configurable"),
                    boolean(cfg),
                });
            }
            const g = LangOps.lookupAccessor(p, "\x00g:", key);
            const s = LangOps.lookupAccessor(p, "\x00s:", key);
            if (g != null or s != null) {
                return Collection.make(false, &.{
                    str("get"),
                    if (g) |gv| rehydrateOwner(gv.*, V.makeCall(c)) else .undef,
                    str("set"),
                    if (s) |sv| rehydrateOwner(sv.*, V.makeCall(c)) else .undef,
                    str("enumerable"),
                    boolean(true),
                    str("configurable"),
                    boolean(cfg),
                });
            }
        }
        if (eq(u8, key, "length")) {
            return Collection.make(false, &.{
                str("value"),
                Builtins.size(c.arity),
                str("writable"),
                boolean(false),
                str("enumerable"),
                boolean(false),
                str("configurable"),
                boolean(true),
            });
        }
        if (eq(u8, key, "name")) {
            return Collection.make(false, &.{
                str("value"),
                str(""),
                str("writable"),
                boolean(false),
                str("enumerable"),
                boolean(false),
                str("configurable"),
                boolean(true),
            });
        }
        if (eq(u8, key, "prototype")) {
            return Collection.make(false, &.{
                str("value"),
                ensurePrototype(c),
                str("writable"),
                boolean(true),
                str("enumerable"),
                boolean(false),
                str("configurable"),
                boolean(false),
            });
        }
        return .undef;
    }
};
