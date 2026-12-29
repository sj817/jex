// Class metadata contains only stable module slot numbers and native code
// pointers. Instances own their fields, never a copy of the method table.
const Class = struct {
    const Kind = enum { ctor, method, static_method, getter, setter, static_getter, static_setter, fields, statics };
    const Method = struct { kind: Kind, name: []const u8, code: *const fn (Frame) V };
    const Target = struct { kind: enum { construct, base, parent_method }, slot: usize, base: V, key: []const u8 };
    parent: ?usize,
    builtin_error: ?[]const u8 = null,
    methods: []const Method,
    var table: [@max(1, globals.len)]Class = undefined;

    fn idOf(value: V) usize {
        if (value != .collection or !value.collection.is_class) fail("expected class constructor");
        return value.collection.class_id.?;
    }
    fn create(slot: usize, parent: V, derived: bool, methods: []const Method) V {
        defer parent.drop();
        table[slot] = .{ .parent = if (derived) idOf(parent) else null, .builtin_error = null, .methods = methods };
        const value = Collection.make(false, &.{});
        value.collection.is_class = true;
        value.collection.class_id = slot;
        return value;
    }
    fn createBuiltinError(slot: usize, err_name: []const u8, methods: []const Method) V {
        table[slot] = .{ .parent = null, .builtin_error = err_name, .methods = methods };
        const value = Collection.make(false, &.{});
        value.collection.is_class = true;
        value.collection.class_id = slot;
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
        for (table[slot].methods) |m| {
            if (m.kind == kind and std.mem.eql(u8, m.name, name)) return m;
        }
        return null;
    }
    fn findAccessor(start: usize, is_static: bool, is_setter: bool, name: []const u8) ?Method {
        const want: Kind = if (is_static) (if (is_setter) .static_setter else .static_getter) else (if (is_setter) .setter else .getter);
        var cursor: ?usize = start;
        while (cursor) |id| : (cursor = table[id].parent) {
            if (find(id, want, name)) |m| return m;
        }
        return null;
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
                LangOps.initBuiltinError(err_name, receiver, args);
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
                const receiver = Collection.make(false, &.{});
                receiver.collection.class_id = slot;
                if (run(slot, receiver, args)) |override| {
                    receiver.drop();
                    return override;
                }
                return receiver;
            },
            .base => {
                if (table[target.slot].parent) |parent| {
                    if (run(parent, target.base, args)) |ov| ov.drop();
                } else if (table[target.slot].builtin_error) |err_name| {
                    LangOps.initBuiltinError(err_name, target.base, args);
                } else unreachable;
                if (pending != null) return .undef;
                fields(target.slot, target.base, .fields);
                return .undef;
            },
            .parent_method => return callDyn(table[target.slot].parent.?, target.base, target.key, args),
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
