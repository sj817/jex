// EventEmitter, class, dynamic, and user method dispatch.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const Builtins = _zls.Builtins;
const CallableProps = _zls.CallableProps;
const Class = _zls.Class;
const Flow = _zls.Flow;
const FnOwnerDetach = _zls.FnOwnerDetach;
const LangOps = _zls.LangOps;
const NodeEvents = _zls.NodeEvents;
const Objects = _zls.Objects;
const ProxyOps = _zls.ProxyOps;
const V = _zls.V;
const fail = _zls.fail;
const globalSlot = _zls.globalSlot;
const str = _zls.str;
var pending: ?V = null;
// @jex-zls:end
pub const BuiltinsDispatch = struct {
    const arg = Builtins.arg;
    const eq = std.mem.eql;
    const release = Builtins.release;
    inline fn dispatchKey(name: []const u8) u16 {
        return if (name.len == 0 or name.len > 255)
            0
        else
            (@as(u16, @intCast(name.len)) << 8) | name[0];
    }

    fn dispatchEmitterMethod(name: []const u8, base: V, ee: V, args: []const V) V {
        return switch (dispatchKey(name)) {
            dispatchKey("on") => if (name[1] == 'n')
                NodeEvents.emitterSubMethod("on", base, ee, args)
            else
                fail("unsupported EventEmitter method"),
            dispatchKey("off") => if (eq(u8, name, "off"))
                NodeEvents.emitterSubMethod("off", base, ee, args)
            else
                fail("unsupported EventEmitter method"),
            dispatchKey("once") => if (eq(u8, name, "once"))
                NodeEvents.emitterSubMethod("once", base, ee, args)
            else
                fail("unsupported EventEmitter method"),
            dispatchKey("emit") => if (eq(u8, name, "emit"))
                NodeEvents.emitterSubMethod("emit", base, ee, args)
            else
                fail("unsupported EventEmitter method"),
            dispatchKey("listeners") => if (eq(u8, name, "listeners"))
                NodeEvents.emitterSubMethod("listeners", base, ee, args)
            else
                fail("unsupported EventEmitter method"),
            dispatchKey("eventNames") => if (eq(u8, name, "eventNames"))
                NodeEvents.emitterSubMethod("eventNames", base, ee, args)
            else
                fail("unsupported EventEmitter method"),
            dispatchKey("addListener") => if (eq(u8, name, "addListener"))
                NodeEvents.emitterSubMethod("addListener", base, ee, args)
            else
                fail("unsupported EventEmitter method"),
            dispatchKey("rawListeners") => if (eq(u8, name, "rawListeners"))
                NodeEvents.emitterSubMethod("rawListeners", base, ee, args)
            else
                fail("unsupported EventEmitter method"),
            dispatchKey("listenerCount") => if (eq(u8, name, "listenerCount"))
                NodeEvents.emitterSubMethod("listenerCount", base, ee, args)
            else
                fail("unsupported EventEmitter method"),
            dispatchKey("removeListener") => if (eq(u8, name, "removeListener"))
                NodeEvents.emitterSubMethod("removeListener", base, ee, args)
            else
                fail("unsupported EventEmitter method"),
            dispatchKey("prependListener") => if (eq(u8, name, "prependListener"))
                NodeEvents.emitterSubMethod("prependListener", base, ee, args)
            else
                fail("unsupported EventEmitter method"),
            dispatchKey("setMaxListeners") => if (eq(u8, name, "setMaxListeners"))
                NodeEvents.emitterSubMethod("setMaxListeners", base, ee, args)
            else
                fail("unsupported EventEmitter method"),
            dispatchKey("getMaxListeners") => if (eq(u8, name, "getMaxListeners"))
                NodeEvents.emitterSubMethod("getMaxListeners", base, ee, args)
            else
                fail("unsupported EventEmitter method"),
            dispatchKey("removeAllListeners") => if (eq(u8, name, "removeAllListeners"))
                NodeEvents.emitterSubMethod("removeAllListeners", base, ee, args)
            else
                fail("unsupported EventEmitter method"),
            dispatchKey("prependOnceListener") => if (eq(u8, name, "prependOnceListener"))
                NodeEvents.emitterSubMethod("prependOnceListener", base, ee, args)
            else
                fail("unsupported EventEmitter method"),
            else => fail("unsupported EventEmitter method"),
        };
    }

    fn dispatchClassMethod(name: []const u8, base: V, args: []const V) V {
        const c = base.asCol();
        const kind: Class.Kind = if (c.is_class) .static_method else .method;
        var cursor = c.class_id;
        while (cursor) |slot| : (cursor = Class.table[slot].parent) {
            if (Class.find(slot, kind, name)) |m| {
                defer base.drop();

                return m.code(.{ .receiver = base, .args = args });
            }

            if (!c.is_class) {
                if (globalSlot(slot).asCol().props) |p| {
                    if (p.lookup(name)) |sl| {
                        return CallableProps.invokeSlot(sl, base, args);
                    }
                }
            }
        }

        if (comptime feat.events) {
            if (!c.is_class) {
                if (c.lookup("\x00ee")) |ee_sl| {
                    defer base.drop();
                    defer release(args);

                    return dispatchEmitterMethod(name, base, ee_sl.*, args);
                }
            }
        }

        if (c.has_proto) {
            if (CallableProps.lookupProtoProp(base, c, name)) |fv| {
                return CallableProps.invokeVal(fv, base, args);
            }
        }

        if (!c.is_class) {
            if (c.lookup(name)) |sl| {
                if (sl.isCall()) return CallableProps.invokeSlot(sl, base, args);
            }

            if (eq(u8, name, "hasOwnProperty") or eq(u8, name, "propertyIsEnumerable")) {
                defer base.drop();
                defer release(args);
                return Objects.objectHasOwn(&.{ base.read(), arg(args, 0).read() });
            }

            if (eq(u8, name, "toString")) {
                defer base.drop();
                defer release(args);
                return str("[object Object]");
            }

            if (eq(u8, name, "valueOf")) {
                defer release(args);
                return base;
            }

            if (eq(u8, name, "isPrototypeOf")) {
                defer base.drop();
                defer release(args);
                return V.makeBool(false);
            }
        }

        if (c.lookup(name)) |sl| {
            if (sl.isCall()) return CallableProps.invokeSlot(sl, base, args);
        }

        if (c.has_proto) {
            if (CallableProps.lookupProtoProp(base, c, name)) |pv| {
                return CallableProps.invokeVal(pv, base, args);
            }
        }

        base.drop();
        release(args);
        fail("unknown class method");
    }

    fn dispatchDynamicMethod(name: []const u8, base: V, args: []const V) ?V {
        if (comptime feat.proxy) {
            if (ProxyOps.isProxy(base)) {
                defer base.drop();

                const prop = ProxyOps.trapGet(base, str(name), base);
                defer prop.drop();

                if (pending != null) {
                    release(args);
                    return .undef;
                }

                if (prop.isCall()) return prop.asCall().callWithReceiver(base, args);
                if (ProxyOps.isProxy(prop)) return ProxyOps.trapApply(prop, base, args);
                release(args);
                return Flow.throwError("TypeError", "Property is not a function");
            }
        }

        if (base.isCol()) {
            const c = base.asCol();
            if (c.kind == .object) {
                if (c.lookup(name)) |slot| return CallableProps.invokeSlot(slot, base, args);
                if (c.has_accessor) {
                    if (LangOps.lookupAccessor(c, "\x00g:", name)) |g| {
                        const gf = CallableProps.rehydrateOwner(g.*, base);
                        defer gf.drop();
                        const gv = if (gf.isCall())
                            gf.asCall().callWithReceiver(base, &.{})
                        else if ((comptime feat.proxy) and ProxyOps.isProxy(gf))
                            ProxyOps.trapApply(gf, base, &.{})
                        else
                            V.undef;
                        return CallableProps.invokeVal(gv, base, args);
                    }
                }

                if (c.class_id != null) return dispatchClassMethod(name, base, args);
                if (c.has_proto) {
                    if (CallableProps.lookupProtoProp(base, c, name)) |fv| {
                        return CallableProps.invokeVal(fv, base, args);
                    }
                }
                if (comptime feat.obj_extra) {
                    const op = Objects.protoSentinel(0, &.{});
                    defer op.drop();
                    if (op.isCol()) {
                        if (CallableProps.lookupMethodVal(base, op.asCol(), name)) |fv| {
                            return CallableProps.invokeVal(fv, base, args);
                        }
                    }
                }
            }

            if (c.props) |p| {
                if (CallableProps.lookupMethodVal(base, p, name)) |fv| {
                    return CallableProps.invokeVal(fv, base, args);
                }
            }

            if (comptime @hasDecl(Class, "tryCallArrayMethod")) {
                if ((c.kind == .array or c.kind == .map or c.kind == .set) and c.class_id != null) {
                    if (Class.tryCallArrayMethod(name, base, args)) |res| {
                        return res;
                    }
                }
            }
        } else if (base.isCall()) {
            if (CallableProps.lookupCallableMethodVal(base, name)) |fv| {
                if (fv.isUndef()) {
                    if (CallableProps.getProps(base.asCall())) |p| {
                        if (p.has_weak) {
                            if (FnOwnerDetach.lookupWeakFnProp(p.id, name)) |wf| {
                                fv.drop();
                                return CallableProps.invokeVal(wf, base, args);
                            }
                        }
                    }
                }
                return CallableProps.invokeVal(fv, base, args);
            }
        }

        if (base.isStr()) {
            if (eq(u8, name, "toLocaleLowerCase")) {
                return Builtins.method("toLowerCase", base, args);
            }
            if (eq(u8, name, "toLocaleUpperCase")) {
                return Builtins.method("toUpperCase", base, args);
            }
        }

        return null;
    }

    fn dispatchUserMethod(name: []const u8, base: V, args: []const V) V {
        if (dispatchDynamicMethod(name, base, args)) |res| return res;
        if (base.isCol() and base.asCol().kind == .object) {
            defer base.drop();
            defer release(args);
            return Flow.throwError("TypeError", "Property is not a function");
        }
        if (base.isUndef() or base.isNil()) {
            defer release(args);
            return Flow.throwError("TypeError", "Cannot read properties of null or undefined");
        }
        CallableProps.failMethod(name, base);
    }
};
