// Function-as-object properties, ES5 prototype constructors, prototype-chain lookup, and host expando props.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const Collection = _zls.Collection;
const V = _zls.V;
// @jex-zls:end
pub const FnOwnerDetach = struct {
    const eq = std.mem.eql;

    fn detachBoxedOwner(cell: *Collection, obj: *Collection) bool {
        if (cell.kind != .array or cell.items.len != 1 or !cell.items[0].isUndef() or obj.kind != .object) {
            return false;
        }
        var changed = false;
        const step: usize = if (obj.isDense()) 1 else 2;
        var i: usize = if (obj.isDense()) 0 else 1;
        while (i < obj.items.len) : (i += step) {
            const prop = obj.items[i];
            if (!prop.isCall()) continue;
            const env = prop.asCall().env orelse continue;
            if (env.refs != 1 or env.items.len == 0) continue;
            const lim = @min(env.items.len, 32);
            var mask: u64 = 0;
            for (env.items[0..lim], 0..) |it, j| {
                if (it.isCol() and it.asCol().id == cell.id) {
                    mask |= (@as(u64, 1) << @as(u6, @intCast(j + 32)));
                }
            }
            if (mask == 0) continue;
            for (env.items[0..lim], 0..) |*slot, j| {
                if ((mask & (@as(u64, 1) << @as(u6, @intCast(j + 32)))) != 0) {
                    slot.replace(.undef);
                }
            }
            env.owner_slots |= mask;
            changed = true;
        }
        if (!changed) return false;
        Collection.epoch += 1;
        return !obj.reaches(cell);
    }

    inline fn ownerMaskBit(i: usize) u64 {
        return if (i < 32) ((@as(u64, 1) << @as(u6, @intCast(i))) | (@as(u64, 1) << @as(u6, @intCast(i + 32)))) else 0;
    }

    fn detachClosureFor(owner: *Collection, value: V) ?V {
        if (!use_arc or !value.isCall()) return null;
        const env = value.asCall().env orelse return null;
        if (env.id == owner.id or env.items.len == 0 or (env.refs != 1 and owner.kind != .array)) {
            return null;
        }
        const lim = @min(env.items.len, 32);
        var mask: u64 = 0;
        for (env.items[0..lim], 0..) |it, i| if (it.storage()) |s| {
            if (s.id == owner.id) {
                mask |= (@as(u64, 1) << @as(u6, @intCast(i)));
            } else if (s.kind == .array and s.items.len == 1) {
                if (s.items[0].storage()) |in| {
                    if (in.id == owner.id) {
                        mask |= (@as(u64, 1) << @as(u6, @intCast(i + 32)));
                    }
                }
            }
        };
        if (mask == 0) return null;
        for (env.items, 0..) |it, i| {
            if ((mask & ownerMaskBit(i)) != 0) continue;
            if (it.storage()) |n| {
                Collection.epoch += 1;
                if (n.reaches(owner)) return null;
            }
        }
        if (env.props) |p| {
            Collection.epoch += 1;
            if (p.reaches(owner)) return null;
        }
        if (env.refs == 1) {
            for (env.items[0..lim], 0..) |*slot, i| if ((mask & ownerMaskBit(i)) != 0) slot.replace(.undef);
            env.owner_slots |= mask;
            return value;
        }

        const copy = Collection.make(true, &.{});
        copy.asCol().allocItems(env.items.len);
        for (env.items, 0..) |it, i| copy.asCol().items[i] = if ((mask & ownerMaskBit(i)) != 0) .undef else it.read();
        if (env.props) |p| copy.asCol().props = p.read().asCol();
        copy.asCol().owner_slots = env.owner_slots | mask;
        const old = value.asCall();
        value.drop();
        return V.makeCall(.{ .code = old.code, .arity = old.arity, .named = 0, .env = copy.asCol(), .fn_kind = old.fn_kind });
    }

    fn detachOwnerClosure(self: *Collection, value: V) ?V {
        if (!use_arc) return null;
        if (self.kind == .array and self.items.len == 1 and value.isCol() and value.asCol().kind == .object)
            return if (detachBoxedOwner(self, value.asCol())) value else null;
        return if (self.kind == .object) detachClosureFor(self, value) else null;
    }

    fn rehydrateOwner(val: V, owner: V) V {
        if (val.isCall()) {
            if (val.asCall().env) |env| {
                if (env.owner_slots != 0) {
                    const copy = Collection.make(true, &.{});
                    copy.asCol().allocItems(env.items.len);
                    for (env.items, 0..) |it, i| {
                        const d_bit: u64 = if (i < 32) (@as(u64, 1) << @as(u6, @intCast(i))) else 0;
                        const b_bit: u64 = if (i < 32) (@as(u64, 1) << @as(u6, @intCast(i + 32))) else 0;
                        copy.asCol().items[i] = if ((env.owner_slots & d_bit) != 0) owner.read() else if ((env.owner_slots & b_bit) != 0) Collection.make(true, &.{owner.read()}) else it.read();
                    }

                    if (env.props) |p| copy.asCol().props = p.read().asCol();
                    return V.makeCall(.{ .code = val.asCall().code, .arity = val.asCall().arity, .named = 0, .env = copy.asCol(), .fn_kind = val.asCall().fn_kind });
                }
            }
        }

        return val.read();
    }
};
