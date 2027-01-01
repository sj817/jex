// Class metadata contains only stable module slot numbers and native code
// pointers. Instances own their fields, never a copy of the method table.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const globals = _zls.globals;
const Builtins = _zls.Builtins;
const CallableProps = _zls.CallableProps;
const ClassArray = _zls.ClassArray;
const ClassCache = _zls.ClassCache;
const Collection = _zls.Collection;
const ContainerSet = _zls.ContainerSet;
const Frame = _zls.Frame;
const NodeEvents = _zls.NodeEvents;
const PropIndex = _zls.PropIndex;
const ProxyOps = _zls.ProxyOps;
const ShapeTable = _zls.ShapeTable;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const globalSlot = _zls.globalSlot;
var pending: ?V = null;
// @jex-zls:end
pub const Class = struct {
    const Kind = enum {
        ctor,
        method,
        static_method,
        getter,
        setter,
        static_getter,
        static_setter,
        fields,
        statics,
    };
    const Method = struct { kind: Kind, name: []const u8, code: *const fn (Frame) V };
    const Target = struct { kind: enum { construct, base, parent_method }, slot: usize, base: V, key: []const u8 };
    parent: ?usize = null,
    parent_proto_id: u64 = 0,
    parent_is_call: bool = false,
    builtin_error: ?[]const u8 = null,
    methods: []const Method = &.{},
    ctor_code: ?*const fn (Frame) V = null,
    fields_code: ?*const fn (Frame) V = null,
    statics_code: ?*const fn (Frame) V = null,
    inst_shape: u32 = 0,
    cls_shape: u32 = 0,
    has_accessors: bool = false,
    chain_has_accessors: bool = false,
    is_array: bool = false,
    is_map: bool = false,
    is_set: bool = false,
    method_const: bool = true,
    chain_method_const: bool = true,
    inst_cap_hint: u8 = 0xFF,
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

    inline fn invalidateProto(slot: usize) void {
        if (!table[slot].method_const) return;
        table[slot].method_const = false;
        bumpProtoEpoch();
        resetFindCache();
    }

    inline fn ensureEpoch(slot: usize) void {
        if (table[slot].valid_epoch == proto_epoch) return;
        refreshEpoch(slot);
    }

    fn refreshEpoch(slot: usize) void {
        var has_acc = false;
        var is_arr = false;
        var m_const = true;
        var cursor: ?usize = slot;
        var depth: usize = 0;
        while (cursor) |id| : (cursor = table[id].parent) {
            if (depth > table.len) break;
            depth += 1;
            if (table[id].has_accessors) has_acc = true;
            if (!table[id].method_const) m_const = false;
            if (table[id].builtin_error) |bn| {
                if (std.mem.eql(u8, bn, "Array")) is_arr = true;
                if (std.mem.eql(u8, bn, "Map")) table[slot].is_map = true;
                if (std.mem.eql(u8, bn, "Set")) table[slot].is_set = true;
            }
        }
        table[slot].chain_has_accessors = has_acc;
        table[slot].is_array = is_arr;
        table[slot].chain_method_const = m_const;
        table[slot].valid_epoch = proto_epoch;
    }

    const Meta = struct { ctor: ?*const fn (Frame) V = null, fields: ?*const fn (Frame) V = null, statics: ?*const fn (Frame) V = null, has_acc: bool = false };

    fn scanMethods(methods: []const Method) Meta {
        var out: Meta = .{};
        for (methods) |m| switch (m.kind) {
            .ctor => if (std.mem.eql(u8, m.name, "constructor")) {
                out.ctor = m.code;
            },
            .fields => if (m.name.len == 0) {
                out.fields = m.code;
            },
            .statics => if (m.name.len == 0) {
                out.statics = m.code;
            },
            .getter, .setter, .static_getter, .static_setter => out.has_acc = true,
            else => {},
        };
        return out;
    }

    fn hintCap(slot: usize, cap: usize) void {
        table[slot].inst_cap_hint = @intCast(@min(cap, 16));
    }

    fn idOf(value: V) usize {
        if (!value.isCol() or !value.asCol().is_class) fail("expected class constructor");
        return value.asCol().class_id.?;
    }

    fn register(slot: usize, next_parent: ?usize, err_name: ?[]const u8, methods: []const Method, reuse: bool) V {
        const prev = table[slot];
        if (prev.cls_shape != 0 and prev.parent != next_parent) bumpProtoEpoch();
        const cls_s = if (reuse) prev.cls_shape else ShapeTable.allocRoot();
        const inst_s = if (reuse) prev.inst_shape else ShapeTable.allocRoot();
        const meta = scanMethods(methods);
        const cap_seed: u8 = if (reuse) prev.inst_cap_hint else if (next_parent) |p| table[p].inst_cap_hint else 0xFF;
        table[slot] = .{
            .parent = next_parent,
            .builtin_error = err_name,
            .methods = methods,
            .ctor_code = meta.ctor,
            .fields_code = meta.fields,
            .statics_code = meta.statics,
            .inst_shape = inst_s,
            .cls_shape = cls_s,
            .has_accessors = meta.has_acc,
            .chain_has_accessors = meta.has_acc or (if (next_parent) |p| table[p].chain_has_accessors else false),
            .is_array = if (err_name) |en| std.mem.eql(u8, en, "Array") else if (next_parent) |p| isArrayBase(p) else false,
            .is_map = if (err_name) |en| std.mem.eql(u8, en, "Map") else if (next_parent) |p| table[p].is_map else false,
            .is_set = if (err_name) |en| std.mem.eql(u8, en, "Set") else if (next_parent) |p| table[p].is_set else false,
            .method_const = true,
            .chain_method_const = if (next_parent) |p| table[p].chain_method_const else true,
            .inst_cap_hint = cap_seed,
            .valid_epoch = proto_epoch,
        };
        resetFindCache();
        const value = Collection.make(false, &.{});
        value.asCol().is_class = true;
        value.asCol().class_id = slot;
        value.asCol().shape_id = cls_s;
        return value;
    }

    fn create(slot: usize, parent: V, derived: bool, methods: []const Method) V {
        defer parent.drop();
        var next_parent: ?usize = null;
        var p_proto: u64 = 0;
        var p_call = false;
        if (derived) {
            if (parent.isCall()) {
                p_call = true;
                ClassCache.setParentCall(slot, parent);
                const pv = CallableProps.ensurePrototype(parent.asCall());
                defer pv.drop();
                if (pv.isCol() and pv.asCol().kind == .object) {
                    p_proto = pv.asCol().id;
                    next_parent = ContainerSet.unwrapCallParent(parent, pv);
                }
            } else next_parent = idOf(parent);
        }
        const prev = table[slot];
        const reuse = prev.cls_shape != 0 and prev.parent == next_parent and prev.parent_is_call == p_call and prev.builtin_error == null;
        const cls = register(slot, next_parent, null, methods, reuse);
        table[slot].parent_proto_id = p_proto;
        table[slot].parent_is_call = p_call;
        return cls;
    }

    fn createBuiltinError(slot: usize, err_name: []const u8, methods: []const Method) V {
        const prev = table[slot];
        const reuse = prev.cls_shape != 0 and prev.parent == null and prev.builtin_error != null and std.mem.eql(u8, prev.builtin_error.?, err_name);
        return register(slot, null, err_name, methods, reuse);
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
        if (e.valid and e.slot == slot and e.kind == kind and e.name.len == name.len and (e.name.ptr == name.ptr or std.mem.eql(u8, e.name, name))) {
            return e.method;
        }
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
        ensureEpoch(start);
        if (!table[start].chain_method_const) return true;
        var cursor: ?usize = start;
        while (cursor) |id| : (cursor = table[id].parent) {
            if ((comptime globals.len > 0) and id < globals.len) {
                if (globals[id]) |gv| if (gv.isCol() and gv.asCol().props != null) return true;
            }
        }
        return false;
    }

    fn canCacheSet(start: usize) bool {
        ensureEpoch(start);
        if (!table[start].chain_method_const) return false;
        if (!any_computed_accessor and table[start].chain_has_accessors) return false;
        var cursor: ?usize = start;
        while (cursor) |id| : (cursor = table[id].parent) {
            if (any_computed_accessor and table[id].has_accessors) return false;
            if ((comptime globals.len > 0) and id < globals.len) {
                if (globals[id]) |gv| if (gv.isCol() and gv.asCol().props != null) return false;
            }
        }
        return true;
    }

    fn fields(slot: usize, receiver: V, kind: Kind) void {
        const code = if (kind == .fields) table[slot].fields_code else table[slot].statics_code;
        if (code) |f| f(.{ .receiver = receiver, .args = &.{} }).drop();
    }

    fn initialize(slot: usize) void {
        fields(slot, globalSlot(slot).*, .statics);
    }

    fn isCtorOverride(v: V) bool {
        if (v.isCall()) return true;
        if (!v.isCol()) return false;
        if ((comptime feat.bigint) and v.asCol().kind == .bigint) return false;
        if ((comptime feat.symbol) and v.asCol().kind == .symbol) return false;
        return true;
    }

    const isArrayBase = ClassArray.isArrayBase;
    const getArrayClassProp = ClassArray.getArrayClassProp;
    const tryCallArrayMethod = ClassArray.tryCallArrayMethod;
    const callArraySuperMethod = ClassArray.callArraySuperMethod;
    const defineComputed = ClassCache.defineComputed;
    const lookupSymbol = ClassCache.lookupSymbol;
    const ensurePrototype = ClassCache.ensurePrototype;
    const protoOf = ClassCache.protoOf;
    const lookupDynProp = ClassCache.lookupDynProp;

    fn callParentMethod(slot: usize, receiver: V, name: []const u8, args: []const V) V {
        const kind: Kind = if (receiver.asCol().is_class) .static_method else .method;
        var cursor = table[slot].parent;
        while (cursor) |id| : (cursor = table[id].parent) {
            if (!receiver.asCol().is_class and !table[id].method_const) {
                if (globalSlot(id).asCol().props) |p| {
                    if (p.lookup(name)) |sl| return CallableProps.invokeSlot(sl, receiver, args);
                }
            }
            if (find(id, kind, name)) |m| {
                defer receiver.drop();
                return m.code(.{ .receiver = receiver, .args = args });
            }
        }
        if (!receiver.asCol().is_class and receiver.asCol().kind == .array and isArrayBase(slot)) {
            defer receiver.drop();
            defer Builtins.release(args);
            return callArraySuperMethod(name, receiver, receiver.asCol(), args);
        }
        receiver.drop();
        Builtins.release(args);
        fail("unknown class method");
    }

    fn run(slot: usize, receiver: V, args: []const V) ?V {
        const ctor = table[slot].ctor_code;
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
        } else if (table[slot].parent_is_call) {
            if (ctor == null) {
                ClassCache.callParentBase(slot, receiver, args);
                if (pending != null) return null;
                fields(slot, receiver, .fields);
                return null;
            }
        } else if (table[slot].builtin_error) |err_name| {
            if (ctor == null) {
                ContainerSet.initBuiltinBase(err_name, receiver, args);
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
        if (ctor) |f| {
            const ret = f(.{ .receiver = receiver, .args = args });
            if (pending == null and isCtorOverride(ret)) return ret;
            ret.drop();
        } else Builtins.release(args);
        return null;
    }

    fn tryCall(comptime name: []const u8, start: usize, receiver: V, args: []const V) ?V {
        const kind: Kind = if (receiver.asCol().is_class) .static_method else .method;
        var cursor: ?usize = start;
        while (cursor) |slot| : (cursor = table[slot].parent) {
            if (!receiver.asCol().is_class and !table[slot].method_const) {
                if (globalSlot(slot).asCol().props) |p| {
                    if (p.lookup(name)) |sl| return CallableProps.invokeSlot(sl, receiver, args);
                }
            }
            if (find(slot, kind, name)) |m| {
                defer receiver.drop();
                return m.code(.{ .receiver = receiver, .args = args });
            }
        }
        if (comptime feat.events) {
            if (!receiver.asCol().is_class) {
                if (receiver.asCol().lookup("\x00ee")) |ee_sl| {
                    defer receiver.drop();
                    defer Builtins.release(args);
                    return NodeEvents.emitterSubMethod(name, receiver, ee_sl.*, args);
                }
            }
        }
        return null;
    }

    fn call(comptime name: []const u8, start: usize, receiver: V, args: []const V) V {
        if (tryCall(name, start, receiver, args)) |res| return res;
        defer receiver.drop();
        defer Builtins.release(args);
        fail("unknown class method");
    }

    const callDyn = ClassCache.callDyn;

    fn invoke(target: Target, args: []const V) V {
        switch (target.kind) {
            .construct => {
                defer target.base.drop();
                if (comptime feat.proxy) {
                    if (ProxyOps.isProxy(target.base)) {
                        return ProxyOps.trapConstruct(target.base, args, target.base);
                    }
                }
                if (target.base.isCall()) {
                    return CallableProps.construct(target.base.asCall(), args);
                }
                const slot = idOf(target.base);
                const cls = &table[slot];
                const is_arr = if (cls.valid_epoch == proto_epoch) cls.is_array else isArrayBase(slot);
                const receiver: V = if (is_arr) Collection.make(true, &.{}) else if (cls.is_map) Collection.makeTable(.map) else if (cls.is_set) Collection.makeTable(.set) else blk: {
                    const hint = cls.inst_cap_hint;
                    const cap: usize = if (hint == 0xFF) 8 else @min(@as(usize, hint), 16);
                    Collection.next_id += 1;
                    const c = Collection.createWithCap(.object, 0, cap, Collection.next_id);
                    c.shape_id = cls.inst_shape;
                    if (Collection.use_dense_vals and c.shape_id != 0) c.setDense(true);
                    break :blk V.makeCol(c);
                };
                receiver.asCol().class_id = slot;
                if (run(slot, receiver, args)) |override| {
                    receiver.drop();
                    return override;
                }
                if (pending != null) {
                    receiver.drop();
                    return .undef;
                }
                if (!is_arr and !cls.is_map and !cls.is_set) {
                    const n = receiver.asCol().items.len;
                    const hint = cls.inst_cap_hint;
                    if (hint == 0xFF or (n <= 16 and n > hint)) {
                        cls.inst_cap_hint = @intCast(@min(n, 16));
                    }
                }
                return receiver;
            },
            .base => {
                if (table[target.slot].parent) |parent| {
                    if (run(parent, target.base, args)) |ov| ov.drop();
                } else if (table[target.slot].parent_is_call) {
                    ClassCache.callParentBase(target.slot, target.base, args);
                } else if (table[target.slot].builtin_error) |err_name| {
                    ContainerSet.initBuiltinBase(err_name, target.base, args);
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
        if (constructor.isCall()) {
            return boolean(CallableProps.isInstanceOf(value, constructor.asCall()));
        }
        const expected = idOf(constructor);
        if (!value.isCol() or value.asCol().is_class) return boolean(false);
        var cursor = value.asCol().class_id;
        while (cursor) |slot| : (cursor = table[slot].parent) {
            if (slot == expected) return boolean(true);
        }
        return boolean(false);
    }
};
