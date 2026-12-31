// Class metadata contains only stable module slot numbers and native code
// pointers. Instances own their fields, never a copy of the method table.
const Class = struct {
    const Kind = enum { ctor, method, static_method, getter, setter, static_getter, static_setter, fields, statics };
    const Method = struct { kind: Kind, name: []const u8, code: *const fn (Frame) V };
    const Target = struct { kind: enum { construct, base, parent_method }, slot: usize, base: V, key: []const u8 };
    parent: ?usize = null,
    builtin_error: ?[]const u8 = null,
    methods: []const Method = &.{},
    inst_shape: u32 = 0,
    cls_shape: u32 = 0,
    has_accessors: bool = false,
    chain_has_accessors: bool = false,
    is_array: bool = false,
    inst_cap_hint: u8 = 0,
    valid_epoch: u32 = 0,
    var table: [@max(1, globals.len)]Class = @splat(.{});
    var proto_epoch: u32 = 1;
    var any_computed_accessor: bool = false;
    const FindCache = struct { slot: usize = 0, kind: Kind = .ctor, name: []const u8 = &.{}, method: ?Method = null, valid: bool = false };
    var find_cache: [256]FindCache = @splat(.{});
    inline fn findCacheIdx(slot: usize, kind: Kind, name: []const u8) usize {
        return ((slot *% 2654435761) ^ (@as(usize, @intFromEnum(kind)) *% 40503) ^ PropIndex.hashKey(name)) & 255;
    }
    fn resetFindCache() void {
        @memset(&find_cache, FindCache{});
    }
    inline fn bumpProtoEpoch() void {
        proto_epoch +%= 1;
        if (proto_epoch == 0) proto_epoch = 1;
    }
    inline fn ensureEpoch(slot: usize) void {
        if (table[slot].valid_epoch == proto_epoch) return;
        refreshEpoch(slot);
    }
    fn refreshEpoch(slot: usize) void {
        var has_acc = false;
        var is_arr = false;
        var cursor: ?usize = slot;
        var depth: usize = 0;
        while (cursor) |id| : (cursor = table[id].parent) {
            if (depth > table.len) break;
            depth += 1;
            if (table[id].has_accessors) has_acc = true;
            if (table[id].builtin_error) |bn| {
                if (std.mem.eql(u8, bn, "Array")) is_arr = true;
            }
        }
        table[slot].chain_has_accessors = has_acc;
        table[slot].is_array = is_arr;
        table[slot].valid_epoch = proto_epoch;
    }

    fn methodsHaveAccessors(methods: []const Method) bool {
        for (methods) |m| switch (m.kind) {
            .getter, .setter, .static_getter, .static_setter => return true,
            else => {},
        };
        return false;
    }
    fn idOf(value: V) usize {
        if (value != .collection or !value.collection.is_class) fail("expected class constructor");
        return value.collection.class_id.?;
    }
    fn create(slot: usize, parent: V, derived: bool, methods: []const Method) V {
        defer parent.drop();
        const next_parent: ?usize = if (derived) idOf(parent) else null;
        const prev = table[slot];
        if (prev.cls_shape != 0 and prev.parent != next_parent) bumpProtoEpoch();
        const reuse = prev.cls_shape != 0 and prev.parent == next_parent and prev.builtin_error == null;
        const cls_s = if (reuse) prev.cls_shape else ShapeTable.allocRoot();
        const inst_s = if (reuse) prev.inst_shape else ShapeTable.allocRoot();
        const own_acc = methodsHaveAccessors(methods);
        table[slot] = .{
            .parent = next_parent,
            .builtin_error = null,
            .methods = methods,
            .inst_shape = inst_s,
            .cls_shape = cls_s,
            .has_accessors = own_acc,
            .chain_has_accessors = own_acc or (if (next_parent) |p| table[p].chain_has_accessors else false),
            .is_array = if (next_parent) |p| isArrayBase(p) else false,
            .inst_cap_hint = if (reuse) prev.inst_cap_hint else 0,
            .valid_epoch = proto_epoch,
        };
        resetFindCache();
        const value = Collection.make(false, &.{});
        value.collection.is_class = true;
        value.collection.class_id = slot;
        value.collection.shape_id = cls_s;
        return value;
    }
    fn createBuiltinError(slot: usize, err_name: []const u8, methods: []const Method) V {
        const prev = table[slot];
        if (prev.cls_shape != 0 and prev.parent != null) bumpProtoEpoch();
        const reuse = prev.cls_shape != 0 and prev.parent == null and prev.builtin_error != null and std.mem.eql(u8, prev.builtin_error.?, err_name);
        const cls_s = if (reuse) prev.cls_shape else ShapeTable.allocRoot();
        const inst_s = if (reuse) prev.inst_shape else ShapeTable.allocRoot();
        const own_acc = methodsHaveAccessors(methods);
        table[slot] = .{
            .parent = null,
            .builtin_error = err_name,
            .methods = methods,
            .inst_shape = inst_s,
            .cls_shape = cls_s,
            .has_accessors = own_acc,
            .chain_has_accessors = own_acc,
            .is_array = std.mem.eql(u8, err_name, "Array"),
            .inst_cap_hint = if (reuse) prev.inst_cap_hint else 0,
            .valid_epoch = proto_epoch,
        };
        resetFindCache();
        const value = Collection.make(false, &.{});
        value.collection.is_class = true;
        value.collection.class_id = slot;
        value.collection.shape_id = cls_s;
        return value;
    }
    fn createExpr(slot: usize, named: bool, parent: V, derived: bool, methods: []const Method) V {
        _ = named;
        const cls = create(slot, parent, derived, methods);
        if (globals[slot]) |old| old.drop();
        globals[slot] = cls.read();
        fields(slot, cls, .statics);
        return cls;
    }
    fn createExprBuiltinError(slot: usize, named: bool, err_name: []const u8, methods: []const Method) V {
        _ = named;
        const cls = createBuiltinError(slot, err_name, methods);
        if (globals[slot]) |old| old.drop();
        globals[slot] = cls.read();
        fields(slot, cls, .statics);
        return cls;
    }
    fn hasClass(start: ?usize, target_slot: usize) bool {
        var cursor = start;
        while (cursor) |id| : (cursor = table[id].parent) {
            if (id == target_slot) return true;
        }
        return false;
    }
    fn find(slot: usize, kind: Kind, name: []const u8) ?Method {
        const methods = table[slot].methods;
        if (methods.len == 0) return null;
        const ci = findCacheIdx(slot, kind, name);
        const e = find_cache[ci];
        if (e.valid and e.slot == slot and e.kind == kind and e.name.len == name.len and (e.name.ptr == name.ptr or std.mem.eql(u8, e.name, name))) return e.method;
        var found: ?Method = null;
        for (methods) |m| {
            if (m.kind == kind and std.mem.eql(u8, m.name, name)) {
                found = m;
                break;
            }
        }
        find_cache[ci] = .{ .slot = slot, .kind = kind, .name = name, .method = found, .valid = true };
        return found;
    }
    fn findAccessor(start: usize, is_static: bool, is_setter: bool, name: []const u8) ?Method {
        ensureEpoch(start);
        if (!any_computed_accessor and !table[start].chain_has_accessors) return null;
        const want: Kind = if (is_static) (if (is_setter) .static_setter else .static_getter) else (if (is_setter) .setter else .getter);
        var cursor: ?usize = start;
        while (cursor) |id| : (cursor = table[id].parent) {
            if (find(id, want, name)) |m| return m;
        }
        return null;
    }
    fn findMethod(start: usize, is_static: bool, name: []const u8) ?Method {
        const want: Kind = if (is_static) .static_method else .method;
        var cursor: ?usize = start;
        while (cursor) |id| : (cursor = table[id].parent) {
            if (find(id, want, name)) |m| return m;
        }
        return null;
    }
    fn hasDynProps(start: usize) bool {
        var cursor: ?usize = start;
        while (cursor) |id| : (cursor = table[id].parent) {
            if (comptime globals.len > 0) if (id < globals.len) if (globals[id]) |gv| {
                if (gv == .collection and gv.collection.props != null) return true;
            };
        }
        return false;
    }
    fn canCacheSet(start: usize) bool {
        ensureEpoch(start);
        if (!any_computed_accessor and table[start].chain_has_accessors) return false;
        var cursor: ?usize = start;
        while (cursor) |id| : (cursor = table[id].parent) {
            if (any_computed_accessor and table[id].has_accessors) return false;
            if (comptime globals.len > 0) if (id < globals.len) if (globals[id]) |gv| {
                if (gv == .collection and gv.collection.props != null) return false;
            };
        }
        return true;
    }
    fn fields(slot: usize, receiver: V, kind: Kind) void {
        if (find(slot, kind, "")) |init| init.code(.{ .receiver = receiver, .args = &.{} }).drop();
    }
    fn initialize(slot: usize) void {
        fields(slot, globalSlot(slot).*, .statics);
    }
    fn isCtorOverride(v: V) bool {
        if (v == .callable) return true;
        if (v != .collection) return false;
        if ((comptime feat.bigint) and v.collection.kind == .bigint) return false;
        if ((comptime feat.symbol) and v.collection.kind == .symbol) return false;
        return true;
    }
    fn isArrayBase(start: usize) bool {
        ensureEpoch(start);
        return table[start].is_array;
    }
    fn initBuiltinArray(receiver: V, args: []const V) void {
        defer Builtins.release(args);
        const a = receiver.collection;
        if (args.len == 0) return;
        if (args.len == 1 and args[0] == .num) {
            const n = args[0].num;
            if (!std.math.isFinite(n) or n < 0 or n > 4294967295.0 or @trunc(n) != n) {
                _ = Flow.throwError("RangeError", "Invalid array length");
                return;
            }
            const len: usize = @intFromFloat(n);
            for (a.items) |it| it.drop();
            a.allocItems(len);
            if (len > 0) @memset(a.items, .undef);
            return;
        }
        for (a.items) |it| it.drop();
        a.allocItems(args.len);
        for (args, 0..) |item, i| a.items[i] = item.read();
    }
    fn getArrayClassProp(base: V, self: *Collection, name: []const u8) ?V {
        var next = self.class_id;
        while (next) |id| : (next = table[id].parent) {
            if (find(id, .getter, name)) |m| {
                const guard = base.read();
                defer guard.drop();
                return m.code(.{ .receiver = base, .args = &.{} });
            }
            if (find(id, .setter, name) != null) return .undef;
            if (find(id, .method, name)) |m|
                return .{ .callable = .{ .code = m.code, .arity = 0, .named = 0, .env = null } };
        }
        if (std.mem.eql(u8, name, "constructor")) return globalSlot(self.class_id.?).read();
        return lookupDynProp(self, name, base);
    }
    fn tryCallArrayMethod(name: []const u8, base: V, args: []const V) ?V {
        var cursor = base.collection.class_id;
        while (cursor) |slot| : (cursor = table[slot].parent) {
            if (find(slot, .method, name)) |m| {
                defer base.drop();
                return m.code(.{ .receiver = base, .args = args });
            }
            if (find(slot, .getter, name)) |m| {
                const guard = base.read();
                defer guard.drop();
                const fv = m.code(.{ .receiver = base, .args = &.{} });
                if (pending != null) {
                    fv.drop();
                    base.drop();
                    Builtins.release(args);
                    return .undef;
                }
                return CallableProps.invokeVal(fv, base, args);
            }
            if (globalSlot(slot).collection.props) |p| {
                if (p.lookup(name)) |sl| return CallableProps.invokeSlot(sl, base, args);
            }
        }
        return null;
    }
    fn callArraySuperMethod(name: []const u8, base: V, a: *Collection, args: []const V) V {
        inline for (.{ "at", "entries", "every", "filter", "find", "findIndex", "forEach", "includes", "indexOf", "join", "keys", "map", "pop", "push", "reduce", "slice", "some", "values" }) |m| {
            if (std.mem.eql(u8, name, m)) {
                if (comptime std.mem.eql(u8, m, "push") or std.mem.eql(u8, m, "pop")) {
                    if (!use_arc) fail("array mutation requires ARC");
                }
                return Builtins.array(m, base, a, args);
            }
        }
        if (comptime feat.array_extra) {
            inline for (.{ "concat", "copyWithin", "fill", "findLast", "findLastIndex", "flat", "flatMap", "lastIndexOf", "reduceRight", "reverse", "shift", "sort", "splice", "toReversed", "toSorted", "toSpliced", "unshift", "with" }) |m| {
                if (std.mem.eql(u8, name, m)) return Builtins.array(m, base, a, args);
            }
        }
        if (std.mem.eql(u8, name, "toString")) return Builtins.array("join", base, a, &.{});
        if (std.mem.eql(u8, name, "valueOf")) return base.read();
        fail("unknown class method");
    }
    fn callParentMethod(slot: usize, receiver: V, name: []const u8, args: []const V) V {
        const kind: Kind = if (receiver.collection.is_class) .static_method else .method;
        var cursor = table[slot].parent;
        while (cursor) |id| : (cursor = table[id].parent) {
            if (find(id, kind, name)) |m| {
                defer receiver.drop();
                return m.code(.{ .receiver = receiver, .args = args });
            }
            if (!receiver.collection.is_class) if (globalSlot(id).collection.props) |p| {
                if (p.lookup(name)) |sl| return CallableProps.invokeSlot(sl, receiver, args);
            };
        }
        if (!receiver.collection.is_class and receiver.collection.kind == .array and isArrayBase(slot)) {
            defer receiver.drop();
            defer Builtins.release(args);
            return callArraySuperMethod(name, receiver, receiver.collection, args);
        }
        receiver.drop();
        Builtins.release(args);
        fail("unknown class method");
    }
    fn run(slot: usize, receiver: V, args: []const V) ?V {
        const ctor = find(slot, .ctor, "constructor");
        // Explicit derived constructors run the field initializers after
        // their super call. Implicit constructors forward the original args.
        if (table[slot].parent) |parent| {
            if (ctor == null) {
                const over = run(parent, receiver, args);
                if (pending != null) {
                    if (over) |ov| ov.drop();
                    return null;
                }
                fields(slot, over orelse receiver, .fields);
                return over;
            }
        } else if (table[slot].builtin_error) |err_name| {
            if (ctor == null) {
                if (std.mem.eql(u8, err_name, "Array")) initBuiltinArray(receiver, args) else LangOps.initBuiltinError(err_name, receiver, args);
                if (pending != null) return null;
                fields(slot, receiver, .fields);
                return null;
            }
        } else {
            fields(slot, receiver, .fields);
            if (pending != null) {
                Builtins.release(args);
                return null;
            }
        }
        if (ctor) |m| {
            const ret = m.code(.{ .receiver = receiver, .args = args });
            if (pending == null and isCtorOverride(ret)) return ret;
            ret.drop();
        } else Builtins.release(args);
        return null;
    }
    fn defineComputed(args: []const V) V {
        defer Builtins.release(args);
        const slot: usize = @intFromFloat(Builtins.arg(args, 0).num);
        const is_static = Builtins.arg(args, 1).truthy();
        const kind = Builtins.arg(args, 2).str.bytes;
        const key_v = Builtins.arg(args, 3);
        const fn_v = Builtins.arg(args, 4);
        const cls = globalSlot(slot).collection;
        if (!std.mem.eql(u8, kind, "method")) {
            table[slot].has_accessors = true;
            any_computed_accessor = true;
            bumpProtoEpoch();
        }
        const dst = if (is_static) cls else CallableProps.ensureExpando(cls);
        if (comptime feat.symbol) if (key_v == .collection and key_v.collection.kind == .symbol) {
            const sid = key_v.collection.data.symbol.?.id;
            if (std.mem.eql(u8, kind, "method")) {
                if (dst.lookupSymbol(sid)) |sl| sl.replace(fn_v.read()) else CallableProps.appendRaw(dst, key_v.read(), fn_v.read());
                return .undef;
            }
            const prefix = if (std.mem.eql(u8, kind, "get")) "\x00sg:" else "\x00ss:";
            const mk = std.fmt.allocPrint(allocator, "{s}{d}", .{ prefix, sid }) catch @panic("out of memory");
            if (dst.lookup(mk)) |sl| {
                allocator.free(mk);
                sl.replace(fn_v.read());
            } else CallableProps.appendRaw(dst, String.adopt(mk), fn_v.read());
            return .undef;
        };
        const k = Objects.keyString(key_v);
        defer k.drop();
        if (std.mem.eql(u8, kind, "method")) {
            if (dst.lookup(k.str.bytes)) |sl| sl.replace(fn_v.read()) else CallableProps.appendRaw(dst, k.read(), fn_v.read());
            return .undef;
        }
        const prefix = if (std.mem.eql(u8, kind, "get")) "\x00g:" else "\x00s:";
        const mk = std.mem.concat(allocator, u8, &.{ prefix, k.str.bytes }) catch @panic("out of memory");
        if (dst.lookup(mk)) |sl| {
            allocator.free(mk);
            sl.replace(fn_v.read());
        } else CallableProps.appendRaw(dst, String.adopt(mk), fn_v.read());
        return .undef;
    }
    fn lookupSymbol(self: *Collection, sid: u64, base: V) ?V {
        var cursor = self.class_id;
        var sbuf: [40]u8 = undefined;
        const gk = std.fmt.bufPrint(&sbuf, "\x00sg:{d}", .{sid}) catch unreachable;
        var pbuf: [40]u8 = undefined;
        const sk = std.fmt.bufPrint(&pbuf, "\x00ss:{d}", .{sid}) catch unreachable;
        while (cursor) |id| : (cursor = table[id].parent) {
            const cls = globalSlot(id).collection;
            const src = if (self.is_class) cls else (cls.props orelse continue);
            if (src.lookupSymbol(sid)) |sl| return sl.read();
            if (src.lookup(gk)) |g| {
                if (g.* != .callable) return .undef;
                const guard = base.read();
                defer guard.drop();
                const gf = g.read();
                defer gf.drop();
                return gf.callable.callWithReceiver(base, &.{});
            }
            if (src.lookup(sk) != null) return .undef;
        }
        return null;
    }
    fn ensurePrototype(cls: *Collection) V {
        const p = CallableProps.ensureExpando(cls);
        p.class_id = cls.class_id;
        return (V{ .collection = p }).read();
    }
    fn protoOf(c: *Collection) ?V {
        const cid = c.class_id orelse return null;
        if (comptime globals.len == 0) return null;
        if (cid >= globals.len) return null;
        if (c.is_class) {
            const pid = table[cid].parent orelse return null;
            return if (pid < globals.len and globals[pid] != null) globals[pid].?.read() else null;
        }
        const cls_v = globals[cid] orelse return null;
        if (cls_v.collection.props != null and cls_v.collection.props.?.id == c.id) {
            const pid = table[cid].parent orelse return null;
            return if (pid < globals.len and globals[pid] != null) ensurePrototype(globals[pid].?.collection) else null;
        }
        return ensurePrototype(cls_v.collection);
    }
    fn lookupDynProp(self: *Collection, name: []const u8, base: V) ?V {
        if (self.is_class) return null;
        var cursor = self.class_id;
        while (cursor) |id| : (cursor = table[id].parent) {
            const p = globalSlot(id).collection.props orelse continue;
            if (p.lookup(name)) |sl| return sl.read();
            if (LangOps.lookupAccessor(p, "\x00g:", name)) |g| {
                if (g.* != .callable) return .undef;
                const guard = base.read();
                defer guard.drop();
                const gf = g.read();
                defer gf.drop();
                return gf.callable.callWithReceiver(base, &.{});
            }
            if (LangOps.lookupAccessor(p, "\x00s:", name) != null) return .undef;
        }
        return null;
    }
    fn tryCall(comptime name: []const u8, start: usize, receiver: V, args: []const V) ?V {
        const kind: Kind = if (receiver.collection.is_class) .static_method else .method;
        var cursor: ?usize = start;
        while (cursor) |slot| : (cursor = table[slot].parent) {
            if (find(slot, kind, name)) |m| {
                defer receiver.drop();
                return m.code(.{ .receiver = receiver, .args = args });
            }
            if (!receiver.collection.is_class) if (globalSlot(slot).collection.props) |p| {
                if (p.lookup(name)) |sl| return CallableProps.invokeSlot(sl, receiver, args);
            };
        }
        if (comptime feat.events) if (!receiver.collection.is_class) {
            if (receiver.collection.lookup("\x00ee")) |ee_sl| {
                defer receiver.drop();
                defer Builtins.release(args);
                return NodeEvents.emitterSubMethod(name, receiver, ee_sl.*, args);
            }
        };
        return null;
    }
    fn call(comptime name: []const u8, start: usize, receiver: V, args: []const V) V {
        if (tryCall(name, start, receiver, args)) |res| return res;
        defer receiver.drop();
        defer Builtins.release(args);
        fail("unknown class method");
    }
    fn callDyn(start: usize, receiver: V, name: []const u8, args: []const V) V {
        defer receiver.drop();
        const kind: Kind = if (receiver.collection.is_class) .static_method else .method;
        var cursor: ?usize = start;
        while (cursor) |slot| : (cursor = table[slot].parent) {
            if (find(slot, kind, name)) |m| return m.code(.{ .receiver = receiver, .args = args });
        }
        fail("unknown class method");
    }
    fn invoke(target: Target, args: []const V) V {
        switch (target.kind) {
            .construct => {
                defer target.base.drop();
                if (comptime feat.proxy) if (ProxyOps.isProxy(target.base)) return ProxyOps.trapConstruct(target.base, args, target.base);
                if (target.base == .callable) return CallableProps.construct(target.base.callable, args);
                const slot = idOf(target.base);
                const is_arr = isArrayBase(slot);
                const receiver: V = if (is_arr) Collection.make(true, &.{}) else blk: {
                    Collection.next_id += 1;
                    const c = Collection.createWithCap(.object, 0, @min(@as(usize, table[slot].inst_cap_hint), 16), Collection.next_id);
                    c.shape_id = table[slot].inst_shape;
                    break :blk .{ .collection = c };
                };
                receiver.collection.class_id = slot;
                if (run(slot, receiver, args)) |override| {
                    receiver.drop();
                    return override;
                }
                if (pending != null) {
                    receiver.drop();
                    return .undef;
                }
                if (!is_arr) {
                    const n = receiver.collection.items.len;
                    if (n <= 16 and n > table[slot].inst_cap_hint) table[slot].inst_cap_hint = @intCast(n);
                }
                return receiver;
            },
            .base => {
                if (table[target.slot].parent) |parent| {
                    if (run(parent, target.base, args)) |ov| ov.drop();
                } else if (table[target.slot].builtin_error) |err_name| {
                    if (std.mem.eql(u8, err_name, "Array")) initBuiltinArray(target.base, args) else LangOps.initBuiltinError(err_name, target.base, args);
                } else unreachable;
                if (pending != null) return .undef;
                fields(target.slot, target.base, .fields);
                return target.base.read();
            },
            .parent_method => return callParentMethod(target.slot, target.base, target.key, args),
        }
    }
    fn instance(value: V, constructor: V) V {
        defer value.drop();
        defer constructor.drop();
        if (constructor == .callable) return boolean(CallableProps.isInstanceOf(value, constructor.callable));
        const expected = idOf(constructor);
        if (value != .collection or value.collection.is_class) return boolean(false);
        var cursor = value.collection.class_id;
        while (cursor) |slot| : (cursor = table[slot].parent) {
            if (slot == expected) return boolean(true);
        }
        return boolean(false);
    }
};
