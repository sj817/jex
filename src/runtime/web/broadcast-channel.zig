// Native WHATWG/Node BroadcastChannel runtime (same-process named channel pub/sub via microtasks).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const Microtasks = _zls.Microtasks;
const NodeEvents = _zls.NodeEvents;
const RtHelpers = _zls.RtHelpers;
const V = _zls.V;
const WebEventsBuiltin = _zls.WebEventsBuiltin;
const WebGlobals = _zls.WebGlobals;
const boolean = _zls.boolean;
const fail = _zls.fail;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const BroadcastChannelObj = struct {
    const BcListener = struct { is_error: bool, cb: V, once: bool };

    name: []u8,
    closed: bool = false,
    onmessage: V = .undef,
    onmessageerror: V = .undef,
    listeners: std.ArrayList(BcListener) = .empty,
    owner_col: *Collection,

    fn clearHandlers(self: *BroadcastChannelObj) void {
        const on_msg = self.onmessage;
        const on_err = self.onmessageerror;
        var saved = self.listeners;
        self.onmessage = .undef;
        self.onmessageerror = .undef;
        self.listeners = .empty;
        on_msg.drop();
        on_err.drop();
        for (saved.items) |it| it.cb.drop();
        saved.deinit(allocator);
    }

    fn deinit(self: *BroadcastChannelObj) void {
        BroadcastRuntime.unregister(self.owner_col);
        self.clearHandlers();
        allocator.free(self.name);
        allocator.destroy(self);
    }

    fn reaches(self: *const BroadcastChannelObj, target: *Collection) bool {
        if (self.onmessage.storage()) |n| {
            if (n.reaches(target)) return true;
        }

        if (self.onmessageerror.storage()) |n| {
            if (n.reaches(target)) return true;
        }

        for (self.listeners.items) |it| {
            if (it.cb.storage()) |n| {
                if (n.reaches(target)) return true;
            }
        }

        return false;
    }
};

pub const BroadcastRuntime = struct {
    var channels: std.ArrayList(*Collection) = .empty;
    var pending_count: usize = 0;

    fn register(col: *Collection) void {
        channels.append(allocator, col) catch @panic("out of memory");
    }

    fn unregister(col: *Collection) void {
        if (std.mem.indexOfScalar(*Collection, channels.items, col)) |idx| {
            _ = channels.orderedRemove(idx);
        }
    }

    fn hasActive() bool {
        return pending_count > 0;
    }

    fn cleanup() void {
        while (channels.items.len > 0) {
            const col = channels.pop().?;
            col.data.broadcast_channel.?.clearHandlers();
        }

        channels.clearAndFree(allocator);
        pending_count = 0;
    }
};

pub const BroadcastChannelBuiltin = struct {
    const eq = std.mem.eql;

    fn create(args: []const V) V {
        if (!use_arc) fail("BroadcastChannel requires ARC");
        defer Builtins.release(args);
        if (args.len == 0) {
            return Flow.throwError(
                "TypeError",
                "Failed to construct 'BroadcastChannel': 1 argument required",
            );
        }

        const ch_name = RtHelpers.toWebString(args[0]);
        const bc = allocator.create(BroadcastChannelObj) catch @panic("out of memory");
        bc.* = .{
            .name = ch_name,
            .owner_col = undefined,
        };
        const col_v = Collection.makePtr(.broadcast_channel, "broadcast_channel", bc);
        bc.owner_col = col_v.asCol();
        BroadcastRuntime.register(col_v.asCol());
        return col_v;
    }

    fn getProperty(self: *const BroadcastChannelObj, name: []const u8) V {
        if (eq(u8, name, "name")) return RtHelpers.makeStr(self.name);
        if (eq(u8, name, "onmessage")) {
            if (self.onmessage.isUndef()) {
                return V.nil;
            } else {
                return self.onmessage.read();
            }
        }

        if (eq(u8, name, "onmessageerror")) {
            if (self.onmessageerror.isUndef()) {
                return V.nil;
            } else {
                return self.onmessageerror.read();
            }
        }

        const methods = [_][]const u8{
            "postMessage",
            "close",
            "addEventListener",
            "removeEventListener",
            "dispatchEvent",
            "ref",
            "unref",
        };
        for (methods) |meth| {
            if (eq(u8, name, meth)) fail("BroadcastChannel methods require direct calls");
        }

        return .undef;
    }

    fn setProperty(col: *Collection, name: []const u8, value: V) void {
        const bc = col.data.broadcast_channel.?;
        const is_msg = eq(u8, name, "onmessage");
        if (!is_msg and !eq(u8, name, "onmessageerror")) return;
        if (comptime @hasDecl(feat, "strict_acyclic") and feat.strict_acyclic) {
            if (value.isCall()) {
                if (value.storage()) |node| {
                    Collection.epoch += 1;
                    if (node.reaches(col)) fail("cyclic reference");
                }
            }
        }

        const next: V = if (value.isCall()) value.read() else .undef;
        const slot = if (is_msg) &bc.onmessage else &bc.onmessageerror;
        const old = slot.*;
        slot.* = next;
        old.drop();
    }

    fn snapshotListeners(bc: *BroadcastChannelObj, is_error: bool) std.ArrayList(V) {
        var snap: std.ArrayList(V) = .empty;
        var i: usize = 0;
        while (i < bc.listeners.items.len) {
            const it = bc.listeners.items[i];
            if (it.is_error == is_error) {
                snap.append(allocator, it.cb.read()) catch @panic("out of memory");
                if (it.once) {
                    bc.listeners.orderedRemove(i).cb.drop();
                } else {
                    i += 1;
                }
            } else {
                i += 1;
            }
        }

        return snap;
    }

    fn deliverThunk(frame: Frame) V {
        defer Builtins.release(frame.args);
        if (BroadcastRuntime.pending_count > 0) BroadcastRuntime.pending_count -= 1;
        const dst_col = frame.env[0].asCol();
        const dst = dst_col.data.broadcast_channel.?;
        if (dst.closed or pending != null) return .undef;
        const ev_v = Collection.make(false, &.{
            str("type"),        str("message"),
            str("data"),        frame.env[1].read(),
            str("origin"),      str(""),
            str("lastEventId"), str(""),
            str("source"),      .nil,
            str("ports"),       Collection.make(true, &.{}),
        });
        defer ev_v.drop();
        if (dst.onmessage.isCall()) {
            const handler = dst.onmessage.read();
            defer handler.drop();
            NodeEvents.callBorrowed(handler.asCall(), &.{ev_v}).drop();
        }

        if (pending == null and !dst.closed) {
            var snap = snapshotListeners(dst, false);
            defer RtHelpers.dropList(&snap);
            for (snap.items) |cb| {
                if (pending != null or dst.closed) break;
                NodeEvents.callBorrowed(cb.asCall(), &.{ev_v}).drop();
            }
        }

        return .undef;
    }

    fn postMessageOp(base: V, bc: *BroadcastChannelObj, args: []const V) V {
        if (bc.closed) {
            pending = RtHelpers.makeDomError("InvalidStateError", "BroadcastChannel is closed", 11);
            return .undef;
        }

        const msg_arg = Builtins.arg(args, 0);
        const first_clone = WebGlobals.structuredClone(&.{msg_arg.read()});
        if (pending != null) {
            first_clone.drop();
            return .undef;
        }

        var used_first = false;
        for (BroadcastRuntime.channels.items) |dst_col| {
            if (dst_col.id == base.asCol().id) continue;
            const dst = dst_col.data.broadcast_channel.?;
            if (dst.closed or !eq(u8, dst.name, bc.name)) continue;
            const payload = if (!used_first) blk: {
                used_first = true;
                break :blk first_clone;
            } else WebGlobals.structuredClone(&.{msg_arg.read()});
            if (pending != null) {
                payload.drop();
                return .undef;
            }

            BroadcastRuntime.pending_count += 1;
            const cb = Callable.make(deliverThunk, 0, 0, &.{ dst_col.read(), payload });
            Microtasks.enqueue(.{ .callback = cb });
        }

        if (!used_first) first_clone.drop();
        return .undef;
    }

    fn closeOp(base: V, bc: *BroadcastChannelObj) V {
        if (bc.closed) return .undef;
        bc.closed = true;
        BroadcastRuntime.unregister(base.asCol());
        bc.clearHandlers();
        return .undef;
    }

    fn listenerOp(comptime is_add: bool, base: V, args: []const V) V {
        const bc = base.asCol().data.broadcast_channel.?;
        if (args.len < 2) {
            return Flow.throwError(
                "TypeError",
                "BroadcastChannel listener method requires at least 2 arguments",
            );
        }

        if (args[1].isNil() or args[1].isUndef()) return .undef;
        if (!args[1].isCall()) {
            return Flow.throwError("TypeError", "BroadcastChannel listener must be a function");
        }

        const ev_type = RtHelpers.toWebString(args[0]);
        defer allocator.free(ev_type);
        const is_err = if (eq(u8, ev_type, "message"))
            false
        else if (eq(u8, ev_type, "messageerror"))
            true
        else
            return .undef;
        if (comptime is_add) {
            const opt = Builtins.arg(args, 2);
            if (WebEventsBuiltin.isOptionSignalAborted(opt)) return .undef;
            for (bc.listeners.items) |it| {
                if (it.is_error == is_err and V.same(it.cb, args[1])) return .undef;
            }

            if (comptime @hasDecl(feat, "strict_acyclic") and feat.strict_acyclic) {
                if (args[1].storage()) |node| {
                    Collection.epoch += 1;
                    if (node.reaches(base.asCol())) fail("cyclic reference");
                }
            }

            bc.listeners.append(allocator, .{
                .is_error = is_err,
                .cb = args[1].read(),
                .once = WebEventsBuiltin.parseOnceOption(opt),
            }) catch @panic("out of memory");
        } else {
            for (bc.listeners.items, 0..) |it, idx| {
                if (it.is_error == is_err and V.same(it.cb, args[1])) {
                    bc.listeners.orderedRemove(idx).cb.drop();
                    return .undef;
                }
            }
        }

        return .undef;
    }

    fn dispatchEventOp(base: V, bc: *BroadcastChannelObj, args: []const V) V {
        if (args.len < 1 or !args[0].isCol() or args[0].asCol().kind != .web_event) {
            return Flow.throwError("TypeError", "BroadcastChannel.dispatchEvent requires an Event argument");
        }

        const ev_col = args[0].asCol();
        const ev = ev_col.data.web_event.?;
        if (ev.dispatching) {
            return Flow.throwError("InvalidStateError", "The event is already being dispatched.");
        }

        ev.beginDispatch(base);
        defer ev.endDispatch(ev_col, base.asCol());
        const is_err = if (eq(u8, ev.ev_type, "message"))
            false
        else if (eq(u8, ev.ev_type, "messageerror"))
            true
        else
            return boolean(!ev.default_prevented);
        const handler = if (is_err) bc.onmessageerror else bc.onmessage;
        if (pending == null and !ev.stop_imm and handler.isCall()) {
            const h = handler.read();
            defer h.drop();
            NodeEvents.callBorrowed(h.asCall(), &.{args[0]}).drop();
        }

        var snap = snapshotListeners(bc, is_err);
        defer RtHelpers.dropList(&snap);
        for (snap.items) |cb| {
            if (pending == null and !ev.stop_imm) {
                NodeEvents.callBorrowed(cb.asCall(), &.{args[0]}).drop();
            }
        }

        return boolean(!ev.default_prevented);
    }

    fn method(comptime name: []const u8, base: V, args: []const V) V {
        const bc = base.asCol().data.broadcast_channel.?;
        if (comptime eq(u8, name, "postMessage")) return postMessageOp(base, bc, args);
        if (comptime eq(u8, name, "close")) return closeOp(base, bc);
        if (comptime eq(u8, name, "addEventListener")) return listenerOp(true, base, args);
        if (comptime eq(u8, name, "removeEventListener")) return listenerOp(false, base, args);
        if (comptime eq(u8, name, "dispatchEvent")) return dispatchEventOp(base, bc, args);
        if (comptime eq(u8, name, "ref") or eq(u8, name, "unref")) {
            return base.read();
        }

        fail("unsupported BroadcastChannel method");
    }
};
