// Class metadata contains only stable module slot numbers and native code
// pointers. Instances own their fields, never a copy of the method table.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const globals = _zls.globals;
const CallableProps = _zls.CallableProps;
const ClassArray = _zls.ClassArray;
const ClassCache = _zls.ClassCache;
const ClassInvoke = _zls.ClassInvoke;
const Collection = _zls.Collection;
const ContainerSet = _zls.ContainerSet;
const Frame = _zls.Frame;
const PropIndex = _zls.PropIndex;
const ShapeTable = _zls.ShapeTable;
const V = _zls.V;
const fail = _zls.fail;
const globalSlot = _zls.globalSlot;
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
    const Target = struct {
        kind: enum { construct, base, parent_method },
        slot: usize,
        base: V,
        key: []const u8,
    };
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
    const FindCache = struct {
        slot: usize = 0,
        kind: Kind = .ctor,
        name: []const u8 = &.{},
        method: ?Method = null,
        valid: bool = false,
    };
    var find_cache: [256]FindCache = @splat(.{});

    inline fn findCacheIdx(slot: usize, kind: Kind, name: []const u8) usize {
        const h = (slot *% 2654435761) ^
            (@as(usize, @intFromEnum(kind)) *% 40503) ^
            PropIndex.hashKey(name);
        return h & 255;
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

    const Meta = struct {
        ctor: ?*const fn (Frame) V = null,
        fields: ?*const fn (Frame) V = null,
        statics: ?*const fn (Frame) V = null,
        has_acc: bool = false,
    };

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

    fn register(
        slot: usize,
        next_parent: ?usize,
        err_name: ?[]const u8,
        methods: []const Method,
        reuse: bool,
    ) V {
        const prev = table[slot];
        if (prev.cls_shape != 0 and prev.parent != next_parent) bumpProtoEpoch();
        const cls_s = if (reuse) prev.cls_shape else ShapeTable.allocRoot();
        const inst_s = if (reuse) prev.inst_shape else ShapeTable.allocRoot();
        const meta = scanMethods(methods);
        const cap_seed: u8 = cap_blk: {
            if (reuse) break :cap_blk prev.inst_cap_hint;
            if (next_parent) |p| break :cap_blk table[p].inst_cap_hint;
            break :cap_blk 0xFF;
        };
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
            .chain_has_accessors = meta.has_acc or acc_blk: {
                if (next_parent) |p| break :acc_blk table[p].chain_has_accessors;
                break :acc_blk false;
            },
            .is_array = arr_blk: {
                if (err_name) |en| break :arr_blk std.mem.eql(u8, en, "Array");
                if (next_parent) |p| break :arr_blk isArrayBase(p);
                break :arr_blk false;
            },
            .is_map = map_blk: {
                if (err_name) |en| break :map_blk std.mem.eql(u8, en, "Map");
                if (next_parent) |p| break :map_blk table[p].is_map;
                break :map_blk false;
            },
            .is_set = set_blk: {
                if (err_name) |en| break :set_blk std.mem.eql(u8, en, "Set");
                if (next_parent) |p| break :set_blk table[p].is_set;
                break :set_blk false;
            },
            .method_const = true,
            .chain_method_const = if (next_parent) |p|
                table[p].chain_method_const
            else
                true,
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
        const reuse = prev.cls_shape != 0 and prev.parent == next_parent and
            prev.parent_is_call == p_call and prev.builtin_error == null;
        const cls = register(slot, next_parent, null, methods, reuse);
        table[slot].parent_proto_id = p_proto;
        table[slot].parent_is_call = p_call;
        return cls;
    }

    fn createBuiltinError(slot: usize, err_name: []const u8, methods: []const Method) V {
        const prev = table[slot];
        const reuse = prev.cls_shape != 0 and prev.parent == null and
            prev.builtin_error != null and std.mem.eql(u8, prev.builtin_error.?, err_name);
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
        if (e.valid and e.slot == slot and e.kind == kind and e.name.len == name.len and
            (e.name.ptr == name.ptr or std.mem.eql(u8, e.name, name)))
        {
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
        const want: Kind = want_blk: {
            if (is_static) {
                break :want_blk if (is_setter) .static_setter else .static_getter;
            }
            break :want_blk if (is_setter) .setter else .getter;
        };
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
                if (globals[id]) |gv| {
                    if (gv.isCol() and gv.asCol().props != null) return true;
                }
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
                if (globals[id]) |gv| {
                    if (gv.isCol() and gv.asCol().props != null) return false;
                }
            }
        }
        return true;
    }

    fn fields(slot: usize, receiver: V, kind: Kind) void {
        const code = if (kind == .fields)
            table[slot].fields_code
        else
            table[slot].statics_code;
        if (code) |f| f(.{ .receiver = receiver, .args = &.{} }).drop();
    }

    fn initialize(slot: usize) void {
        fields(slot, globalSlot(slot).*, .statics);
    }
    const isArrayBase = ClassArray.isArrayBase;
    const getArrayClassProp = ClassArray.getArrayClassProp;
    const tryCallArrayMethod = ClassArray.tryCallArrayMethod;
    pub const cleanupParentCalls = ClassCache.cleanupParentCalls;
    pub const setParentCall = ClassCache.setParentCall;
    pub const callParentBase = ClassCache.callParentBase;
    pub const defineComputed = ClassCache.defineComputed;
    pub const lookupSymbol = ClassCache.lookupSymbol;
    pub const ensurePrototype = ClassCache.ensurePrototype;
    pub const protoOf = ClassCache.protoOf;
    pub const lookupDynProp = ClassCache.lookupDynProp;
    pub const callDyn = ClassCache.callDyn;
    pub const isCtorOverride = ClassInvoke.isCtorOverride;
    pub const callParentMethod = ClassInvoke.callParentMethod;
    pub const run = ClassInvoke.run;
    pub const tryCall = ClassInvoke.tryCall;
    pub const call = ClassInvoke.call;
    pub const invoke = ClassInvoke.invoke;
    pub const instance = ClassInvoke.instance;
};
