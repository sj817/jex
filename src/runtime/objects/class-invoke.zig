// Class metadata contains only stable module slot numbers and native code
// pointers. Instances own their fields, never a copy of the method table.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const feat = _zls.feat;
const Builtins = _zls.Builtins;
const CallableProps = _zls.CallableProps;
const Class = _zls.Class;
const ClassArray = _zls.ClassArray;
const ClassCache = _zls.ClassCache;
const Collection = _zls.Collection;
const ContainerSet = _zls.ContainerSet;
const NodeEvents = _zls.NodeEvents;
const ProxyOps = _zls.ProxyOps;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const globalSlot = _zls.globalSlot;
var pending: ?V = null;
// @jex-zls:end
pub const ClassInvoke = struct {
    const Kind = Class.Kind;
    const Method = Class.Method;
    const Target = Class.Target;
    const find = Class.find;
    const findMethod = Class.findMethod;
    const findAccessor = Class.findAccessor;
    const fields = Class.fields;
    const initialize = Class.initialize;
    const hasClass = Class.hasClass;
    const idOf = Class.idOf;
    const hintCap = Class.hintCap;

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
        const kind: Kind = if (receiver.asCol().is_class)
            .static_method
        else
            .method;
        var cursor = Class.table[slot].parent;
        while (cursor) |id| : (cursor = Class.table[id].parent) {
            if (!receiver.asCol().is_class and !Class.table[id].method_const) {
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
        const rc = receiver.asCol();
        if (!rc.is_class) {
            if (rc.lookup(name)) |sl| {
                if (sl.isCall()) return CallableProps.invokeSlot(sl, receiver, args);
            }
            if (rc.has_proto) {
                if (CallableProps.lookupProtoProp(receiver, rc, name)) |pv| {
                    return CallableProps.invokeVal(pv, receiver, args);
                }
            }
        }
        receiver.drop();
        Builtins.release(args);
        fail("unknown class method");
    }

    fn run(slot: usize, receiver: V, args: []const V) ?V {
        const ctor = Class.table[slot].ctor_code;
        // Explicit derived constructors run the field initializers after
        // their super call. Implicit constructors forward the original args.
        if (Class.table[slot].parent) |parent| {
            if (ctor == null) {
                const over = run(parent, receiver, args);

                if (pending != null) {
                    if (over) |ov| ov.drop();
                    return null;
                }
                fields(slot, over orelse receiver, .fields);
                return over;
            }
        } else if (Class.table[slot].parent_is_call) {
            if (ctor == null) {
                ClassCache.callParentBase(slot, receiver, args);

                if (pending != null) return null;
                fields(slot, receiver, .fields);
                return null;
            }
        } else if (Class.table[slot].builtin_error) |err_name| {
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
        const kind: Kind = if (receiver.asCol().is_class)
            .static_method
        else
            .method;
        var cursor: ?usize = start;
        while (cursor) |slot| : (cursor = Class.table[slot].parent) {
            if (!receiver.asCol().is_class and !Class.table[slot].method_const) {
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
        const rc = receiver.asCol();
        if (!rc.is_class) {
            if (rc.lookup(name)) |sl| {
                if (sl.isCall()) return CallableProps.invokeSlot(sl, receiver, args);
            }
            if (rc.has_proto) {
                if (CallableProps.lookupProtoProp(receiver, rc, name)) |pv| {
                    return CallableProps.invokeVal(pv, receiver, args);
                }
            }
        }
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
                const cls = &Class.table[slot];
                const is_arr = if (cls.valid_epoch == Class.proto_epoch)
                    cls.is_array
                else
                    isArrayBase(slot);
                const receiver: V = if (is_arr)
                    Collection.make(true, &.{})
                else if (cls.is_map)
                    Collection.makeTable(.map)
                else if (cls.is_set)
                    Collection.makeTable(.set)
                else blk: {
                    const hint = cls.inst_cap_hint;
                    const cap: usize = if (hint == 0xFF)
                        8
                    else
                        @min(@as(usize, hint), 16);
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
                if (Class.table[target.slot].parent) |parent| {
                    if (run(parent, target.base, args)) |ov| ov.drop();
                } else if (Class.table[target.slot].parent_is_call) {
                    ClassCache.callParentBase(target.slot, target.base, args);
                } else if (Class.table[target.slot].builtin_error) |err_name| {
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
        while (cursor) |slot| : (cursor = Class.table[slot].parent) {
            if (slot == expected) return boolean(true);
        }
        return boolean(false);
    }
};
