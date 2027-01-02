// Class metadata contains only stable module slot numbers and native code
// pointers. Instances own their fields, never a copy of the method table.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const globals = _zls.globals;
const Builtins = _zls.Builtins;
const CallableProps = _zls.CallableProps;
const Class = _zls.Class;
const Collection = _zls.Collection;
const LangOps = _zls.LangOps;
const Objects = _zls.Objects;
const String = _zls.String;
const V = _zls.V;
const fail = _zls.fail;
const globalSlot = _zls.globalSlot;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end
pub const ClassCache = struct {
    const Kind = Class.Kind;
    const invalidateProto = Class.invalidateProto;
    const find = Class.find;
    const bumpProtoEpoch = Class.bumpProtoEpoch;
    const ParentCall = struct { slot: usize, val: V };
    var parent_calls: std.ArrayList(ParentCall) = .empty;

    fn cleanupParentCalls() void {
        for (parent_calls.items) |e| e.val.drop();
        parent_calls.deinit(allocator);
        parent_calls = .empty;
    }

    fn setParentCall(slot: usize, val: V) void {
        for (parent_calls.items) |*e| {
            if (e.slot == slot) {
                e.val.replace(val.read());
                return;
            }
        }
        parent_calls.append(allocator, .{ .slot = slot, .val = val.read() }) catch @panic("out of memory");
    }

    fn callParentBase(slot: usize, receiver: V, args: []const V) void {
        for (parent_calls.items) |e| {
            if (e.slot == slot and e.val.isCall()) {
                e.val.asCall().callWithReceiver(receiver, args).drop();
                return;
            }
        }
        Builtins.release(args);
    }

    pub fn defineComputed(args: []const V) V {
        defer Builtins.release(args);
        const slot: usize = @intFromFloat(Builtins.arg(args, 0).asNum());
        const is_static = Builtins.arg(args, 1).truthy();
        const kind = Builtins.arg(args, 2).asStr().bytes;
        const key_v = Builtins.arg(args, 3);
        const fn_v = Builtins.arg(args, 4);
        const cls = globalSlot(slot).asCol();
        if (!std.mem.eql(u8, kind, "method")) {
            Class.table[slot].has_accessors = true;
            Class.any_computed_accessor = true;
            Class.table[slot].method_const = false;
            bumpProtoEpoch();
        } else if (!is_static) invalidateProto(slot);
        const dst = if (is_static) cls else CallableProps.ensureExpando(cls);
        if (comptime feat.symbol) {
            if (key_v.isCol() and key_v.asCol().kind == .symbol) {
                const sid = key_v.asCol().data.symbol.?.id;
                if (std.mem.eql(u8, kind, "method")) {
                    if (dst.lookupSymbol(sid)) |sl| {
                        sl.replace(fn_v.read());
                    } else {
                        CallableProps.appendRaw(dst, key_v.read(), fn_v.read());
                    }
                    return .undef;
                }
                const prefix = if (std.mem.eql(u8, kind, "get"))
                    "\x00sg:"
                else
                    "\x00ss:";
                const mk = std.fmt.allocPrint(
                    allocator,
                    "{s}{d}",
                    .{ prefix, sid },
                ) catch @panic("out of memory");
                if (dst.lookup(mk)) |sl| {
                    allocator.free(mk);
                    sl.replace(fn_v.read());
                } else CallableProps.appendRaw(dst, String.adopt(mk), fn_v.read());
                return .undef;
            }
        }
        const k = Objects.keyString(key_v);
        defer k.drop();
        if (std.mem.eql(u8, kind, "method")) {
            if (dst.lookup(k.asStr().bytes)) |sl| {
                sl.replace(fn_v.read());
            } else {
                CallableProps.appendRaw(dst, k.read(), fn_v.read());
            }
            return .undef;
        }
        const prefix = if (std.mem.eql(u8, kind, "get")) "\x00g:" else "\x00s:";
        const mk = std.mem.concat(allocator, u8, &.{ prefix, k.asStr().bytes }) catch @panic("out of memory");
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
        while (cursor) |id| : (cursor = Class.table[id].parent) {
            const cls = globalSlot(id).asCol();
            const src = if (self.is_class) cls else (cls.props orelse continue);
            if (src.lookupSymbol(sid)) |sl| return sl.read();
            if (src.lookup(gk)) |g| {
                if (!g.isCall()) return .undef;
                const guard = base.read();
                defer guard.drop();
                const gf = g.read();
                defer gf.drop();
                return gf.asCall().callWithReceiver(base, &.{});
            }
            if (src.lookup(sk) != null) return .undef;
        }

        return null;
    }

    fn ensurePrototype(cls: *Collection) V {
        if (cls.class_id) |cid| invalidateProto(cid);
        const p = CallableProps.ensureExpando(cls);
        p.class_id = cls.class_id;
        return V.makeCol(p).read();
    }

    fn protoOf(c: *Collection) ?V {
        const cid = c.class_id orelse return null;
        if (comptime globals.len == 0) return null;
        if (cid >= globals.len) return null;
        if (c.is_class) {
            const pid = Class.table[cid].parent orelse return null;
            if (pid < globals.len and globals[pid] != null) {
                return globals[pid].?.read();
            }
            return null;
        }

        const cls_v = globals[cid] orelse return null;
        if (cls_v.asCol().props != null and cls_v.asCol().props.?.id == c.id) {
            const pid = Class.table[cid].parent orelse return null;
            if (pid < globals.len and globals[pid] != null) {
                return ensurePrototype(globals[pid].?.asCol());
            }
            return null;
        }

        return ensurePrototype(cls_v.asCol());
    }

    fn lookupDynProp(self: *Collection, name: []const u8, base: V) ?V {
        if (self.is_class) return null;
        var cursor = self.class_id;
        while (cursor) |id| : (cursor = Class.table[id].parent) {
            const p = globalSlot(id).asCol().props orelse continue;
            if (p.lookup(name)) |sl| return sl.read();
            if (LangOps.lookupAccessor(p, "\x00g:", name)) |g| {
                if (!g.isCall()) return .undef;
                const guard = base.read();
                defer guard.drop();
                const gf = g.read();
                defer gf.drop();
                return gf.asCall().callWithReceiver(base, &.{});
            }

            if (LangOps.lookupAccessor(p, "\x00s:", name) != null) return .undef;
        }

        return null;
    }

    fn callDyn(start: usize, receiver: V, name: []const u8, args: []const V) V {
        defer receiver.drop();
        const kind: Kind = if (receiver.asCol().is_class)
            .static_method
        else
            .method;
        var cursor: ?usize = start;
        while (cursor) |slot| : (cursor = Class.table[slot].parent) {
            if (find(slot, kind, name)) |m| {
                return m.code(.{ .receiver = receiver, .args = args });
            }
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

        fail("unknown class method");
    }
};
