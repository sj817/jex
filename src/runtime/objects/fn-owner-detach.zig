// Function-as-object properties, ES5 prototype constructors, prototype-chain lookup, and host expando props.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const Callable = _zls.Callable;
const CallableObj = _zls.CallableObj;
const Collection = _zls.Collection;
const Frame = _zls.Frame;
const V = _zls.V;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end
pub const FnOwnerDetach = struct {
    const eq = std.mem.eql;
    const WeakFnProp = struct {
        props_id: u64,
        key_buf: [16]u8 = @splat(0),
        key_len: u8 = 0,
        env: *Collection,
        code: *const fn (Frame) V,
        arity: u16,
        fn_kind: Callable.FnKind,
    };
    var weak_fn_props: std.ArrayList(WeakFnProp) = .empty;

    fn cleanupWeakFnProps() void {
        weak_fn_props.deinit(allocator);
        weak_fn_props = .empty;
    }

    fn onWeakFnFreed(id: u64) void {
        var i: usize = weak_fn_props.items.len;
        while (i > 0) {
            i -= 1;
            const e = weak_fn_props.items[i];
            if (e.props_id == id or e.env.id == id) _ = weak_fn_props.swapRemove(i);
        }
    }

    fn isWeakParentKey(name: []const u8) bool {
        return eq(u8, name, "BASE") or eq(u8, name, "super_");
    }

    fn registerWeakFnProp(props: *Collection, name: []const u8, c: Callable) bool {
        if (!use_arc or name.len > 16) return false;
        const env = c.env orelse return false;
        var weak_item = WeakFnProp{
            .props_id = props.id,
            .key_len = @intCast(name.len),
            .env = env,
            .code = c.code,
            .arity = c.arity,
            .fn_kind = c.fn_kind,
        };
        @memcpy(weak_item.key_buf[0..name.len], name);
        for (weak_fn_props.items) |*e| {
            if (e.props_id == props.id and e.key_len == name.len and eq(u8, e.key_buf[0..e.key_len], name)) {
                e.* = weak_item;
                props.has_weak = true;
                env.has_weak = true;
                return true;
            }
        }
        weak_fn_props.append(allocator, weak_item) catch @panic("out of memory");
        props.has_weak = true;
        env.has_weak = true;
        return true;
    }

    fn lookupWeakFnProp(props_id: u64, name: []const u8) ?V {
        if (name.len > 16) return null;
        for (weak_fn_props.items) |e| {
            if (e.props_id == props_id and e.key_len == name.len and eq(u8, e.key_buf[0..e.key_len], name)) {
                return V.makeCall(.{
                    .code = e.code,
                    .arity = e.arity,
                    .named = 0,
                    .env = e.env.read().asCol(),
                    .fn_kind = e.fn_kind,
                });
            }
        }
        return null;
    }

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
            if (env.refs != 1 or callRefs(prop) != 1 or env.items.len == 0) continue;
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
        if (i < 32) {
            const sh_lo: u6 = @intCast(i);
            const sh_hi: u6 = @intCast(i + 32);
            return (@as(u64, 1) << sh_lo) | (@as(u64, 1) << sh_hi);
        }
        return 0;
    }

    inline fn callRefs(v: V) u32 {
        return @as(*const CallableObj, @ptrFromInt(v.ptrInt())).refs;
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
        if (env.refs == 1 and callRefs(value) == 1) {
            for (env.items[0..lim], 0..) |*slot, i| if ((mask & ownerMaskBit(i)) != 0) slot.replace(.undef);
            env.owner_slots |= mask;
            return value;
        }

        const copy = Collection.make(true, &.{});
        copy.asCol().allocItems(env.items.len);
        for (env.items, 0..) |it, i| {
            const cleared = (mask & ownerMaskBit(i)) != 0;
            copy.asCol().items[i] = if (cleared) .undef else it.read();
        }
        if (env.props) |p| copy.asCol().props = p.read().asCol();
        copy.asCol().owner_slots = env.owner_slots | mask;

        const old = value.asCall();
        value.drop();
        return V.makeCall(.{
            .code = old.code,
            .arity = old.arity,
            .named = 0,
            .env = copy.asCol(),
            .fn_kind = old.fn_kind,
        });
    }

    fn detachOwnerClosure(self: *Collection, value: V) ?V {
        if (!use_arc) return null;
        if (self.kind == .array and self.items.len == 1 and value.isCol() and value.asCol().kind == .object) {
            if (detachBoxedOwner(self, value.asCol())) return value;
            return null;
        }
        if (self.kind == .object) return detachClosureFor(self, value);
        return null;
    }

    fn rehydrateOwner(val: V, owner: V) V {
        if (val.isCall()) {
            if (val.asCall().env) |env| {
                if (env.owner_slots != 0) {
                    const copy = Collection.make(true, &.{});
                    copy.asCol().allocItems(env.items.len);
                    for (env.items, 0..) |it, i| {
                        const d_bit: u64 = if (i < 32)
                            @as(u64, 1) << @as(u6, @intCast(i))
                        else
                            0;
                        const b_bit: u64 = if (i < 32)
                            @as(u64, 1) << @as(u6, @intCast(i + 32))
                        else
                            0;
                        if ((env.owner_slots & d_bit) != 0) {
                            copy.asCol().items[i] = owner.read();
                        } else if ((env.owner_slots & b_bit) != 0) {
                            copy.asCol().items[i] = Collection.make(true, &.{owner.read()});
                        } else {
                            copy.asCol().items[i] = it.read();
                        }
                    }

                    if (env.props) |p| copy.asCol().props = p.read().asCol();
                    const old_c = val.asCall();
                    return V.makeCall(.{
                        .code = old_c.code,
                        .arity = old_c.arity,
                        .named = 0,
                        .env = copy.asCol(),
                        .fn_kind = old_c.fn_kind,
                    });
                }
            }
        }

        return val.read();
    }
};
