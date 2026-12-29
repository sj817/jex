// Function-as-object properties, ES5 prototype constructors, prototype-chain lookup, and host expando props.
const CallableProps = struct {
    const eq = std.mem.eql;
    var named_props: std.AutoHashMapUnmanaged(usize, *Collection) = .empty;

    fn cleanup() void {
        var it = named_props.valueIterator();
        while (it.next()) |ptr| ptr.*.drop();
        named_props.deinit(allocator);
        named_props = .empty;
    }

    fn getProps(c: Callable) ?*Collection {
        if (c.env) |env| return env.props;
        return if (c.named != 0) named_props.get(c.named) else null;
    }

    fn ensureProps(c: Callable) *Collection {
        if (getProps(c)) |p| return p;
        const p = Collection.make(false, &.{}).collection;
        if (c.env) |env| {
            env.props = p;
        } else {
            named_props.put(allocator, c.named, p) catch @panic("out of memory");
        }
        return p;
    }

    fn canHaveExpando(k: Collection.Kind) bool {
        return k == .http_incoming or k == .http_server_res or k == .http_server or k == .event_emitter;
    }

    fn ensureExpando(self: *Collection) *Collection {
        if (self.props) |p| return p;
        const p = Collection.make(false, &.{}).collection;
        self.props = p;
        return p;
    }

    fn appendRaw(c: *Collection, key: V, val: V) void {
        const len = c.items.len;
        c.items = allocator.realloc(c.items, len + 2) catch @panic("out of memory");
        c.items[len] = key;
        c.items[len + 1] = val;
    }

    fn ensurePrototype(c: Callable) V {
        const p = ensureProps(c);
        if (p.lookup("prototype")) |slot| return slot.read();
        const proto = Collection.make(false, &.{});
        appendRaw(p, str("prototype"), proto.read());
        return proto;
    }

    fn nextProto(cur: *Collection) ?*Collection {
        const pslot = cur.lookup("\x00proto") orelse return null;
        if (pslot.* == .collection and pslot.collection.kind == .object) return pslot.collection;
        if (pslot.* == .callable) return getProps(pslot.callable);
        return null;
    }

    fn lookupProtoSlot(obj: *Collection, key: []const u8) ?*V {
        if (key.len > 0 and key[0] == 0) return null;
        var cur = nextProto(obj);
        var depth: usize = 0;
        while (cur) |p| : (depth += 1) {
            if (depth >= 32) return null;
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
        var depth: usize = 0;
        while (cur) |p| : (depth += 1) {
            if (depth >= 32) return null;
            if (p.lookup(key)) |sl| return sl.read();
            if (LangOps.lookupAccessor(p, "\x00g:", key)) |g| {
                return if (g.* == .callable) g.callable.callWithReceiver(receiver, &.{}) else .undef;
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
                if (s.* == .callable) s.callable.callWithReceiver(receiver, &.{value}).drop() else value.drop();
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
        const base = V{ .collection = self };
        if (p.lookup(key)) |sl| return sl.read();
        if (LangOps.lookupAccessor(p, "\x00g:", key)) |g| {
            return if (g.* == .callable) g.callable.callWithReceiver(base, &.{}) else .undef;
        }
        if (LangOps.lookupAccessor(p, "\x00s:", key) != null) return .undef;
        return lookupProtoProp(base, p, key);
    }

    fn lookupExpandoMethod(self: *Collection, name: []const u8) ?*V {
        const p = self.props orelse return null;
        if (p.lookup(name)) |sl| return sl;
        return lookupProtoSlot(p, name);
    }

    fn invokeSlot(slot: *V, base: V, args: []const V) V {
        if (slot.* == .callable) {
            defer base.drop();
            const fn_val = slot.read();
            defer fn_val.drop();
            return fn_val.callable.callWithReceiver(base, args);
        }
        if (comptime feat.proxy) if (ProxyOps.isProxy(slot.*)) {
            defer base.drop();
            const fn_val = slot.read();
            defer fn_val.drop();
            return ProxyOps.trapApply(fn_val, base, args);
        };
        defer base.drop();
        defer Builtins.release(args);
        return Flow.throwError("TypeError", "Property is not a function");
    }

    fn getProp(base: V, key: V) V {
        const c = base.callable;
        if (comptime feat.symbol) if (key == .collection and key.collection.kind == .symbol) {
            const p = getProps(c) orelse return .undef;
            const sid = key.collection.symbol.?.id;
            if (p.lookupSymbol(sid)) |sl| return sl.read();
            if (lookupProtoSymbol(p, sid)) |sl| return sl.read();
            return .undef;
        };
        var buf: [64]u8 = undefined;
        const name = Collection.property(key, &buf);
        if (comptime feat.test_rt) if (eq(u8, name, "mock")) {
            if (NodeTestMock.getMockProp(c)) |mv| return mv;
        };
        if (comptime feat.util_web) {
            if (NodeUtilMore.getDebuglogProp(c, name)) |dv| return dv;
        }
        if (name.len > 0 and name[0] == 0) return .undef;
        if (getProps(c)) |p| {
            if (p.lookup(name)) |sl| return sl.read();
            if (LangOps.lookupAccessor(p, "\x00g:", name)) |g| {
                return if (g.* == .callable) g.callable.callWithReceiver(base, &.{}) else .undef;
            }
            if (LangOps.lookupAccessor(p, "\x00s:", name) != null) return .undef;
            if (lookupProtoProp(base, p, name)) |pv| return pv;
        }
        if (eq(u8, name, "prototype")) return ensurePrototype(c);
        if (eq(u8, name, "length")) return Builtins.size(c.arity);
        if (eq(u8, name, "name")) return str("");
        return .undef;
    }

    fn defineOnProps(receiver: V, p: *Collection, owner: ?*Collection, key: V, value: V) void {
        if (owner) |o| {
            if (value.storage()) |node| {
                Collection.epoch += 1;
                if (node.reaches(o)) fail("cyclic reference");
            }
        }
        if (comptime feat.symbol) if (key == .collection and key.collection.kind == .symbol) {
            CollectionOps.define(.{ .collection = p }, key.read(), value);
            return;
        };
        var buf: [64]u8 = undefined;
        const name = Collection.property(key, &buf);
        if (p.lookup(name) == null) {
            if (CollectionOps.trySetAccessor(receiver, p, name, value)) return;
            if (trySetProtoAccessor(receiver, p, name, value)) return;
        }
        CollectionOps.define(.{ .collection = p }, key.read(), value);
    }

    fn setProp(base: V, key: V, value: V) void {
        const p = ensureProps(base.callable);
        defineOnProps(base, p, base.callable.env, key, value);
    }

    fn defineExpando(self: *Collection, key: V, value: V) void {
        const p = ensureExpando(self);
        defineOnProps(.{ .collection = self }, p, self, key, value);
    }

    fn construct(c: Callable, args: []const V) V {
        const receiver = Collection.make(false, &.{});
        const proto = ensurePrototype(c);
        defer proto.drop();
        if (proto == .collection and proto.collection.kind == .object) {
            appendRaw(receiver.collection, str("\x00proto"), proto.read());
        }
        const ret = c.callWithReceiver(receiver, args);
        if (pending != null) {
            ret.drop();
            receiver.drop();
            return .undef;
        }
        const is_obj = ret == .callable or (ret == .collection and
            (!((comptime feat.bigint) and ret.collection.kind == .bigint)) and
            (!((comptime feat.symbol) and ret.collection.kind == .symbol)));
        if (is_obj) {
            receiver.drop();
            return ret;
        }
        ret.drop();
        return receiver;
    }

    fn isInstanceOf(value: V, c: Callable) bool {
        if (value != .collection) return false;
        const target_proto = blk: {
            const p = getProps(c) orelse return false;
            const sl = p.lookup("prototype") orelse return false;
            if (sl.* != .collection or sl.collection.kind != .object) return false;
            break :blk sl.collection.id;
        };
        const start: ?*Collection = if (value.collection.kind == .object)
            value.collection
        else
            value.collection.props;
        var cur = if (start) |s| nextProto(s) else null;
        var depth: usize = 0;
        while (cur) |proto| : (depth += 1) {
            if (depth >= 32) return false;
            if (proto.id == target_proto) return true;
            cur = nextProto(proto);
        }
        return false;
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
                for (out.items) |ex| if (ex == .str and eq(u8, ex.str.bytes, kv.str.bytes)) {
                    dup = true;
                    break;
                };
                if (dup) kv.drop() else out.append(allocator, kv) catch @panic("out of memory");
            }
            cur = nextProto(p);
        }
    }

    fn applyAccessorDesc(c: *Collection, owner: ?*Collection, key: V, desc_v: V) ?bool {
        const g_slot = desc_v.collection.lookup("get");
        const s_slot = desc_v.collection.lookup("set");
        if (g_slot == null and s_slot == null) return null;
        if (c.is_frozen) {
            _ = Flow.throwError("TypeError", "Cannot redefine property");
            return false;
        }
        const kname = key.str.bytes;
        const exists = LangOps.hasOwnPublic(c, kname);
        if (!exists and !c.is_extensible) {
            _ = Flow.throwError("TypeError", "Cannot define property, object is not extensible");
            return false;
        }
        if (g_slot) |gs| if (gs.* != .undef) {
            if (gs.* != .callable) {
                _ = Flow.throwError("TypeError", "Getter must be a function");
                return false;
            }
            if (gs.storage()) |n| {
                Collection.epoch += 1;
                if (n.reaches(c) or (owner != null and n.reaches(owner.?))) fail("cyclic reference");
            }
        };
        if (s_slot) |ss| if (ss.* != .undef) {
            if (ss.* != .callable) {
                _ = Flow.throwError("TypeError", "Setter must be a function");
                return false;
            }
            if (ss.storage()) |n| {
                Collection.epoch += 1;
                if (n.reaches(c) or (owner != null and n.reaches(owner.?))) fail("cyclic reference");
            }
        };
        if (comptime feat.lang_ops) _ = LangOps.removeRawKey(c, kname);
        if (g_slot) |gs| {
            const gk = std.mem.concat(allocator, u8, &.{ "\x00g:", kname }) catch @panic("out of memory");
            if (c.lookup(gk)) |dest| {
                allocator.free(gk);
                dest.replace(gs.read());
            } else appendRaw(c, String.adopt(gk), gs.read());
        }
        if (s_slot) |ss| {
            const sk = std.mem.concat(allocator, u8, &.{ "\x00s:", kname }) catch @panic("out of memory");
            if (c.lookup(sk)) |dest| {
                allocator.free(sk);
                dest.replace(ss.read());
            } else appendRaw(c, String.adopt(sk), ss.read());
        }
        return true;
    }

    fn resolveMetaTarget(obj: V, create_if_missing: bool) ?struct { props: *Collection, owner: ?*Collection } {
        if (obj == .callable) {
            const p = if (create_if_missing) ensureProps(obj.callable) else (getProps(obj.callable) orelse return null);
            return .{ .props = p, .owner = obj.callable.env };
        }
        if (obj == .collection) {
            if (obj.collection.kind == .object) return .{ .props = obj.collection, .owner = obj.collection };
            if (canHaveExpando(obj.collection.kind)) {
                const p = if (create_if_missing) ensureExpando(obj.collection) else (obj.collection.props orelse return null);
                return .{ .props = p, .owner = obj.collection };
            }
        }
        return null;
    }

    fn getCallableOwnNames(c: Callable, include_symbols: bool, pack: *Pack) void {
        var has_len = false;
        var has_name = false;
        if (getProps(c)) |p| {
            const keys = Objects.ownVisibleKeys(p, false);
            defer allocator.free(keys);
            for (keys) |kv| {
                if (eq(u8, kv.str.bytes, "length")) has_len = true;
                if (eq(u8, kv.str.bytes, "name")) has_name = true;
                pack.add(kv);
            }
            if (include_symbols and (comptime feat.symbol)) {
                var si: usize = 0;
                while (si < p.items.len) : (si += 2) {
                    if (p.items[si] == .collection and p.items[si].collection.kind == .symbol) pack.add(p.items[si].read());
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
                return Collection.make(false, &.{ str("value"), sl.read(), str("writable"), boolean(wr), str("enumerable"), boolean(is_enum), str("configurable"), boolean(cfg) });
            }
            const g = LangOps.lookupAccessor(p, "\x00g:", key);
            const s = LangOps.lookupAccessor(p, "\x00s:", key);
            if (g != null or s != null) {
                return Collection.make(false, &.{
                    str("get"),          if (g) |gv| gv.read() else .undef,
                    str("set"),          if (s) |sv| sv.read() else .undef,
                    str("enumerable"),   boolean(true),
                    str("configurable"), boolean(cfg),
                });
            }
        }
        if (eq(u8, key, "length")) return Collection.make(false, &.{ str("value"), Builtins.size(c.arity), str("writable"), boolean(false), str("enumerable"), boolean(false), str("configurable"), boolean(true) });
        if (eq(u8, key, "name")) return Collection.make(false, &.{ str("value"), str(""), str("writable"), boolean(false), str("enumerable"), boolean(false), str("configurable"), boolean(true) });
        if (eq(u8, key, "prototype")) return Collection.make(false, &.{ str("value"), ensurePrototype(c), str("writable"), boolean(true), str("enumerable"), boolean(false), str("configurable"), boolean(false) });
        return .undef;
    }
};
