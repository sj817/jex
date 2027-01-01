// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const AsyncResourceOps = _zls.AsyncResourceOps;
const Builtins = _zls.Builtins;
const CallStack = _zls.CallStack;
const CallableProps = _zls.CallableProps;
const Class = _zls.Class;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Iterator = _zls.Iterator;
const LangOps = _zls.LangOps;
const NodeEvents = _zls.NodeEvents;
const Pack = _zls.Pack;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
const plus = _zls.plus;
const str = _zls.str;
var pending: ?V = null;
// @jex-zls:end
pub const LangPrivError = struct {
    const eq = std.mem.eql;
    const defineOwn = LangOps.defineOwn;

    fn hasBrand(slot: usize, is_static: bool, base: V) bool {
        if (!base.isCol() or (base.asCol().kind != .object and base.asCol().kind != .array)) {
            return false;
        }
        if (is_static) return base.asCol().is_class and base.asCol().class_id == slot;
        return !base.asCol().is_class and Class.hasClass(base.asCol().class_id, slot);
    }

    fn lookupPrivSlot(c: *Collection, mangled: []const u8) ?*V {
        if (c.kind == .array) {
            if (c.props) |p| {
                return p.lookup(mangled);
            }
            return null;
        }
        return c.lookup(mangled);
    }

    fn hasPriv(slot: usize, is_static: bool, base: V) V {
        defer base.drop();
        if (!base.isCol() and !base.isCall()) {
            return Flow.throwError("TypeError", "Cannot use 'in' operator to search in non-object");
        }
        return boolean(hasBrand(slot, is_static, base));
    }

    fn getPriv(slot: usize, is_static: bool, base: V, mangled: []const u8) V {
        defer base.drop();
        if (!hasBrand(slot, is_static, base)) {
            return Flow.throwError(
                "TypeError",
                "Cannot read private member from an object whose class did not declare it",
            );
        }
        if (lookupPrivSlot(base.asCol(), mangled)) |sl| {
            return CallableProps.rehydrateOwner(sl.*, base);
        }
        const gk: Class.Kind = if (is_static) .static_getter else .getter;
        if (Class.find(slot, gk, mangled)) |m| {
            return m.code(.{ .receiver = base, .args = &.{} });
        }
        const sk: Class.Kind = if (is_static) .static_setter else .setter;
        if (Class.find(slot, sk, mangled) != null) {
            return Flow.throwError("TypeError", "Private accessor was defined without a getter");
        }
        return Flow.throwError(
            "TypeError",
            "Cannot read private member from an object whose class did not declare it",
        );
    }

    fn setPriv(slot: usize, is_static: bool, base: V, mangled: []const u8, value: V) void {
        if (!use_arc) @compileError("property writes require ARC");
        defer base.drop();
        if (!hasBrand(slot, is_static, base)) {
            value.drop();
            _ = Flow.throwError(
                "TypeError",
                "Cannot write private member to an object whose class did not declare it",
            );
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
            return Flow.throwError(
                "TypeError",
                "Cannot write private member to an object whose class did not declare it",
            );
        }
        if (lookupPrivSlot(base.asCol(), mangled)) |sl| return V.step(sl, inc, prefix);
        const cur = getPriv(slot, is_static, base.read(), mangled);
        if (pending != null) {
            cur.drop();
            return .undef;
        }
        const old_n = cur.number();
        const next_v = num(if (inc) old_n + 1 else old_n - 1);
        setPriv(slot, is_static, base.read(), mangled, next_v);
        if (pending != null) return .undef;
        if (prefix) {
            return next_v;
        }
        return num(old_n);
    }

    fn callPriv(slot: usize, is_static: bool, base: V, mangled: []const u8, args: []const V) V {
        defer base.drop();
        if (!hasBrand(slot, is_static, base)) {
            Builtins.release(args);
            return Flow.throwError(
                "TypeError",
                "Cannot read private member from an object whose class did not declare it",
            );
        }
        const mk: Class.Kind = if (is_static) .static_method else .method;
        if (Class.find(slot, mk, mangled)) |m| {
            return m.code(.{ .receiver = base, .args = args });
        }
        if (lookupPrivSlot(base.asCol(), mangled)) |sl| {
            const fn_v = CallableProps.rehydrateOwner(sl.*, base);
            defer fn_v.drop();
            if (fn_v.isCall()) return fn_v.asCall().callWithReceiver(base, args);
        }
        Builtins.release(args);
        return Flow.throwError("TypeError", "Private member is not callable");
    }

    fn initBuiltinError(err_name: []const u8, receiver: V, args: []const V) void {
        if (comptime feat.events) {
            if (eq(u8, err_name, "EventEmitter")) {
                if (!use_arc) fail("EventEmitter requires ARC");
                defineOwn(receiver, str("\x00ee"), NodeEvents.emitterNew(args));
                return;
            }
        }
        if (comptime feat.als_diag) {
            if (eq(u8, err_name, "AsyncResource")) {
                if (!use_arc) fail("node:async_hooks requires ARC");
                AsyncResourceOps.initSubclass(receiver, args);
                return;
            }
        }
        defer Builtins.release(args);
        receiver.asCol().is_error = true;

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

        const msg_idx: usize = if (is_sup)
            2
        else if (is_agg)
            1
        else
            0;
        const msg_v = Builtins.arg(args, msg_idx);
        const opt_idx: usize = if (is_sup)
            3
        else if (is_agg)
            2
        else
            1;
        const opt_v = Builtins.arg(args, opt_idx);

        const text = if (msg_v.isUndef())
            str("")
        else if (msg_v.isStr())
            msg_v.read()
        else
            plus(str(""), msg_v.read());
        defineOwn(receiver, str("message"), text);
        if (!is_sup and opt_v.isCol() and opt_v.asCol().kind == .object) {
            if (opt_v.asCol().lookup("cause")) |cslot| {
                defineOwn(receiver, str("cause"), cslot.read());
            }
        }
        CallStack.attach(receiver.asCol());
    }

    fn errorCtorCall(args: []const V) V {
        const name_v = if (args.len > 0 and args[0].isStr())
            args[0].read()
        else
            str("Error");
        const err_name = name_v.asStr().bytes;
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
