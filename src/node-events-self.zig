// EventEmitter self-referential closure detachment and rehydration helpers for ARC.
const NodeEventsSelf = struct {
    const Listener = EventEmitterObj.Listener;
    const freeItem = EventEmitterObj.freeItem;
    fn reachesCol(owner: *Collection, fv: V) bool {
        const n = fv.storage() orelse return false;
        Collection.epoch += 1;
        return n.reaches(owner);
    }
    fn wrapEnv(val: V, env: *Collection, copy: *Collection, mask: u64) V {
        if (env.props) |pr| copy.props = pr.read().collection;
        copy.owner_slots = mask;
        return .{ .callable = .{ .code = val.callable.code, .arity = val.callable.arity, .named = 0, .env = copy, .fn_kind = val.callable.fn_kind } };
    }
    fn isBox(v: V) bool {
        return v == .collection and v.collection.kind == .array and v.collection.items.len == 1;
    }
    fn detachSelf(tgt: *Collection, owner: *Collection, val: V, d: usize) ?V {
        if (!use_arc or val != .callable or d > 4) return null;
        const env = val.callable.env orelse return null;
        if (env.id == tgt.id or env.id == owner.id or env.items.len == 0) return null;
        const copy = Collection.make(true, &.{});
        copy.collection.allocItems(env.items.len);
        var mask: u64 = 0;
        var changed = false;
        for (env.items, 0..) |it, i| {
            const box = isBox(it);
            const nv: ?V = if (i >= 32) null else if (it == .collection and it.collection.id == tgt.id) blk: {
                mask |= @as(u64, 1) << @as(u6, @intCast(i));
                break :blk .undef;
            } else if (box and it.collection.items[0] == .collection and it.collection.items[0].collection.id == tgt.id) blk: {
                mask |= @as(u64, 1) << @as(u6, @intCast(i + 32));
                break :blk .undef;
            } else if (box and it.collection.items[0] == .callable and reachesCol(owner, it.collection.items[0])) (if (detachSelf(tgt, owner, it.collection.items[0], d + 1)) |dd| Collection.make(true, &.{dd}) else null) else if (it == .callable and reachesCol(owner, it)) detachSelf(tgt, owner, it, d + 1) else null;
            if (nv) |v| {
                copy.collection.items[i] = v;
                changed = true;
            } else copy.collection.items[i] = it.read();
        }
        if (changed) return wrapEnv(val, env, copy.collection, env.owner_slots | mask);
        copy.drop();
        return null;
    }
    fn rehydrateSelf(val: V, owner: V, d: usize) V {
        if (val != .callable or d > 4) return val.read();
        const env = val.callable.env orelse return val.read();
        const copy = Collection.make(true, &.{});
        copy.collection.allocItems(env.items.len);
        for (env.items, 0..) |it, i| {
            const db: u64 = if (i < 32) @as(u64, 1) << @as(u6, @intCast(i)) else 0;
            const bb: u64 = if (i < 32) @as(u64, 1) << @as(u6, @intCast(i + 32)) else 0;
            copy.collection.items[i] = if ((env.owner_slots & db) != 0) owner.read() else if ((env.owner_slots & bb) != 0) Collection.make(true, &.{owner.read()}) else if (it == .callable) rehydrateSelf(it, owner, d + 1) else if (isBox(it) and it.collection.items[0] == .callable) Collection.make(true, &.{rehydrateSelf(it.collection.items[0], owner, d + 1)}) else it.read();
        }
        return wrapEnv(val, env, copy.collection, 0);
    }
    fn emitRemoved(self: *EventEmitterObj, receiver: V, removed: Listener) void {
        defer freeItem(removed);
        if (pending == null and self.hasStr("removeListener")) {
            const ev_v = removed.key.toV();
            defer ev_v.drop();
            _ = NodeEvents.emitKey(self, receiver, EventKey.strRef("removeListener"), &.{ ev_v, removed.fn_val });
        }
    }
    fn addListener(self: *EventEmitterObj, receiver: V, owner: *Collection, key: EventKey, fn_val: V, once_flag: bool, prepend: bool, pair_id: u64) void {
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
                    item.orig_env_id = if (fn_val == .callable and fn_val.callable.env != null) fn_val.callable.env.?.id else 0;
                    item.detached = true;
                } else det.drop();
            }
            if (!item.detached) {
                item.key.deinit();
                fail("cyclic reference");
            }
        } else item.fn_val = fn_val.read();
        if (prepend) self.listeners.insert(allocator, 0, item) catch @panic("out of memory") else self.listeners.append(allocator, item) catch @panic("out of memory");
    }
};
