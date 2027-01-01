// EventEmitter self-referential closure detachment and rehydration helpers for ARC.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const Collection = _zls.Collection;
const EventEmitterObj = _zls.EventEmitterObj;
const EventKey = _zls.EventKey;
const NodeEvents = _zls.NodeEvents;
const V = _zls.V;
const fail = _zls.fail;
const std = _zls.std;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end

pub const NodeEventsSelf = struct {
    const Listener = EventEmitterObj.Listener;

    const freeItem = EventEmitterObj.freeItem;

    fn reachesCol(owner: *Collection, fv: V) bool {
        const n = fv.storage() orelse return false;
        Collection.epoch += 1;

        return n.reaches(owner);
    }

    fn wrapEnv(val: V, env: *Collection, copy: *Collection, mask: u64) V {
        if (env.props) |pr| copy.props = pr.read().asCol();
        copy.owner_slots = mask;

        return V.makeCall(.{
            .code = val.asCall().code,
            .arity = val.asCall().arity,
            .named = 0,
            .env = copy,
            .fn_kind = val.asCall().fn_kind,
        });
    }

    fn isBox(v: V) bool {
        return v.isCol() and v.asCol().kind == .array and v.asCol().items.len == 1;
    }

    fn detachSelf(tgt: *Collection, owner: *Collection, val: V, d: usize) ?V {
        if (!use_arc or !val.isCall() or d > 4) return null;
        const env = val.asCall().env orelse return null;
        if (env.id == tgt.id or env.id == owner.id or env.items.len == 0) return null;
        const copy = Collection.make(true, &.{});
        copy.asCol().allocItems(env.items.len);
        var mask: u64 = 0;
        var changed = false;
        for (env.items, 0..) |it, i| {
            const box = isBox(it);
            const nv: ?V = if (i >= 32)
                null
            else if (it.isCol() and it.asCol().id == tgt.id) blk: {
                mask |= @as(u64, 1) << @as(u6, @intCast(i));
                break :blk .undef;
            } else if (box and it.asCol().items[0].isCol() and
                it.asCol().items[0].asCol().id == tgt.id)
            blk: {
                mask |= @as(u64, 1) << @as(u6, @intCast(i + 32));
                break :blk .undef;
            } else if (box and it.asCol().items[0].isCall() and reachesCol(owner, it.asCol().items[0]))
                if (detachSelf(tgt, owner, it.asCol().items[0], d + 1)) |dd|
                    Collection.make(true, &.{dd})
                else
                    null
            else if (it.isCall() and reachesCol(owner, it)) detachSelf(
                tgt,
                owner,
                it,
                d + 1,
            ) else null;
            if (nv) |v| {
                copy.asCol().items[i] = v;
                changed = true;
            } else copy.asCol().items[i] = it.read();
        }
        if (changed) return wrapEnv(val, env, copy.asCol(), env.owner_slots | mask);
        copy.drop();
        return null;
    }

    fn rehydrateSelf(val: V, owner: V, d: usize) V {
        if (!val.isCall() or d > 4) return val.read();
        const env = val.asCall().env orelse return val.read();
        const copy = Collection.make(true, &.{});
        copy.asCol().allocItems(env.items.len);
        for (env.items, 0..) |it, i| {
            const db: u64 = if (i < 32) @as(u64, 1) << @as(u6, @intCast(i)) else 0;
            const bb: u64 = if (i < 32)
                @as(u64, 1) << @as(u6, @intCast(i + 32))
            else
                0;
            copy.asCol().items[i] = if ((env.owner_slots & db) != 0)
                owner.read()
            else if ((env.owner_slots & bb) != 0) Collection.make(
                true,
                &.{owner.read()},
            ) else if (it.isCall())
                rehydrateSelf(it, owner, d + 1)
            else if (isBox(it) and it.asCol().items[0].isCall()) Collection.make(
                true,
                &.{rehydrateSelf(it.asCol().items[0], owner, d + 1)},
            ) else it.read();
        }
        return wrapEnv(val, env, copy.asCol(), 0);
    }

    fn emitRemoved(self: *EventEmitterObj, receiver: V, removed: Listener) void {
        defer freeItem(removed);
        if (pending == null and self.hasStr("removeListener")) {
            const ev_v = removed.key.toV();
            defer ev_v.drop();
            _ = NodeEvents.emitKey(
                self,
                receiver,
                EventKey.strRef("removeListener"),
                &.{ ev_v, removed.fn_val },
            );
        }
    }

    fn addListener(
        self: *EventEmitterObj,
        receiver: V,
        owner: *Collection,
        key: EventKey,
        fn_val: V,
        once_flag: bool,
        prepend: bool,
        pair_id: u64,
    ) void {
        if (self.hasStr("newListener")) {
            const ev_v = key.toV();
            defer ev_v.drop();
            _ = NodeEvents.emitKey(self, receiver, EventKey.strRef("newListener"), &.{ ev_v, fn_val });
            if (pending != null) return;
        }
        var item = Listener{ .key = key.clone(), .fn_val = .undef, .once = once_flag, .pair_id = pair_id };
        if (reachesCol(owner, fn_val)) {
            const tgt = receiver.storage() orelse owner;
            if (detachSelf(tgt, owner, fn_val, 0)) |det| {
                if (!reachesCol(owner, det) and (tgt.id == owner.id or !reachesCol(tgt, det))) {
                    item.fn_val = det;
                    if (fn_val.isCall() and fn_val.asCall().env != null) {
                        item.orig_env_id = fn_val.asCall().env.?.id;
                    } else {
                        item.orig_env_id = 0;
                    }
                    item.detached = true;
                } else det.drop();
            }
            if (!item.detached) {
                if (comptime @hasDecl(feat, "strict_acyclic") and feat.strict_acyclic) {
                    item.key.deinit();
                    fail("cyclic reference");
                }
                item.fn_val = fn_val.read();
            }
        } else item.fn_val = fn_val.read();
        if (prepend) {
            self.listeners.insert(allocator, 0, item) catch @panic("out of memory");
        } else {
            self.listeners.append(allocator, item) catch @panic("out of memory");
        }
    }
};
