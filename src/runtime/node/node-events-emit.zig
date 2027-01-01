// Native node:events emit dispatch helper (NodeEventsEmit).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const EventEmitterObj = _zls.EventEmitterObj;
const EventKey = _zls.EventKey;
const Flow = _zls.Flow;
const NodeEvents = _zls.NodeEvents;
const NodeEventsExtra = _zls.NodeEventsExtra;
const V = _zls.V;
const boolean = _zls.boolean;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end

pub const NodeEventsEmit = struct {
    const callBorrowedWithReceiver = NodeEvents.callBorrowedWithReceiver;

    const callBorrowed = NodeEvents.callBorrowed;

    const SnapItem = struct { fn_val: V, ev_val: V = .undef, was_once: bool = false, detached: bool = false };

    fn emitKey(e: *EventEmitterObj, receiver: V, key: EventKey, emit_args: []const V) V {
        const guard = receiver.read();
        defer guard.drop();

        if (comptime feat.symbol)
            if (key.isStr("error") and e.hasKey(EventKey.symRef(91))) {
                _ = emitKey(e, receiver, EventKey.symRef(91), emit_args);

                if (pending != null) return boolean(false);
            };
        var snap: std.ArrayList(SnapItem) = .empty;
        defer snap.deinit(allocator);
        var purge_ids: std.ArrayList(u64) = .empty;

        defer purge_ids.deinit(allocator);
        var i: usize = 0;
        while (i < e.listeners.items.len) {
            const item = e.listeners.items[i];

            if (item.key.matches(key)) {
                if (item.once) {
                    if (item.pair_id != 0) {
                        purge_ids.append(allocator, item.pair_id) catch @panic("out of memory");
                    }
                    const removed = e.listeners.orderedRemove(i);
                    const ev_v = removed.key.toV();
                    removed.key.deinit();
                    snap.append(
                        allocator,
                        .{
                            .fn_val = removed.fn_val,
                            .ev_val = ev_v,
                            .was_once = true,
                            .detached = removed.detached,
                        },
                    ) catch @panic("out of memory");
                } else {
                    snap.append(
                        allocator,
                        .{ .fn_val = item.fn_val.read(), .detached = item.detached },
                    ) catch @panic("out of memory");
                    i += 1;
                }
            } else i += 1;
        }

        if (purge_ids.items.len > 0) NodeEventsExtra.purgePairs(e, receiver, purge_ids.items);
        if (snap.items.len == 0) {
            if (key.isStr("error") and pending == null) {
                if (emit_args.len > 0 and !emit_args[0].isUndef()) {
                    pending = emit_args[0].read();
                } else {
                    pending = Flow.makeNamedError(
                        "Error",
                        str("Unhandled error"),
                    );
                }
            }
            return boolean(false);
        }
        for (snap.items) |it| {
            defer it.fn_val.drop();
            defer it.ev_val.drop();
            if (pending == null and it.was_once and e.hasStr("removeListener")) {
                _ = emitKey(e, receiver, EventKey.strRef("removeListener"), &.{ it.ev_val, it.fn_val });
            }
            if (pending == null) {
                const rf = if_blk_1: {
                    if (it.detached) {
                        break :if_blk_1 EventEmitterObj.rehydrateSelf(it.fn_val, receiver, 0);
                    }
                    break :if_blk_1 it.fn_val.read();
                };
                defer rf.drop();
                var pushed = false;
                if (it.detached and EventEmitterObj.active_len < EventEmitterObj.active_maps.len and
                    rf.isCall() and rf.asCall().env != null and
                    it.fn_val.isCall() and it.fn_val.asCall().env != null)
                {
                    EventEmitterObj.active_maps[EventEmitterObj.active_len] = .{
                        .active_id = rf.asCall().env.?.id,
                        .det_id = it.fn_val.asCall().env.?.id,
                    };
                    EventEmitterObj.active_len += 1;
                    pushed = true;
                }
                defer if (pushed) {
                    EventEmitterObj.active_len -= 1;
                };
                callBorrowedWithReceiver(rf.asCall(), receiver, emit_args).drop();
            }
        }

        return boolean(true);
    }
};
