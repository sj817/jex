// Native node:events (EventEmitter, once) and WHATWG Event, CustomEvent, EventTarget runtime.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const CallableProps = _zls.CallableProps;
const Collection = _zls.Collection;
const EventKey = _zls.EventKey;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const NodeEventsExtra = _zls.NodeEventsExtra;
const NodeEventsSelf = _zls.NodeEventsSelf;
const PromiseBuiltin = _zls.PromiseBuiltin;
const RtHelpers = _zls.RtHelpers;
const String = _zls.String;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const EventEmitterObj = struct {
    const Listener = struct { key: EventKey, fn_val: V, once: bool, pair_id: u64 = 0, orig_env_id: u64 = 0, detached: bool = false };
    const ActiveMap = struct { active_id: u64 = 0, det_id: u64 = 0 };
    var active_maps: [8]ActiveMap = [_]ActiveMap{.{}} ** 8;
    var active_len: usize = 0;
    listeners: std.ArrayList(Listener) = .empty,
    max_listeners: usize = 10,
    fn create() *EventEmitterObj {
        const s = allocator.create(EventEmitterObj) catch @panic("out of memory");
        s.* = .{};
        return s;
    }
    fn freeItem(item: Listener) void {
        item.key.deinit();
        item.fn_val.drop();
    }
    fn deinit(self: *EventEmitterObj) void {
        for (self.listeners.items) |it| freeItem(it);
        self.listeners.deinit(allocator);
        allocator.destroy(self);
    }
    fn reaches(self: *const EventEmitterObj, target: *Collection) bool {
        for (self.listeners.items) |item| if (item.fn_val.storage()) |node| if (node.reaches(target)) return true;
        return false;
    }
    fn dropAt(self: *EventEmitterObj, idx: usize) void {
        freeItem(self.listeners.orderedRemove(idx));
    }
    fn hasKey(self: *const EventEmitterObj, key: EventKey) bool {
        for (self.listeners.items) |item| if (item.key.matches(key)) return true;
        return false;
    }
    fn hasStr(self: *const EventEmitterObj, name: []const u8) bool {
        return self.hasKey(EventKey.strRef(name));
    }
    fn matchesFn(it: Listener, fv: V) bool {
        if (V.same(it.fn_val, fv)) return true;
        if (it.orig_env_id == 0 or !fv.isCall() or it.fn_val.asCall().code != fv.asCall().code) return false;
        const env = fv.asCall().env orelse return false;
        if (env.id == it.orig_env_id) return true;
        const did = if (it.fn_val.isCall() and it.fn_val.asCall().env != null) it.fn_val.asCall().env.?.id else 0;
        for (active_maps[0..active_len]) |m| if (m.active_id == env.id and m.det_id == did) return true;
        return false;
    }
    const reachesCol = NodeEventsSelf.reachesCol;
    const detachSelf = NodeEventsSelf.detachSelf;
    const rehydrateSelf = NodeEventsSelf.rehydrateSelf;
    const emitRemoved = NodeEventsSelf.emitRemoved;
    fn addListener(self: *EventEmitterObj, receiver: V, owner: *Collection, key: EventKey, fn_val: V, once_flag: bool, prepend: bool, pair_id: u64) void {
        NodeEventsSelf.addListener(self, receiver, owner, key, fn_val, once_flag, prepend, pair_id);
    }
    fn removeListener(self: *EventEmitterObj, receiver: V, key: EventKey, fn_val: V) void {
        var i = self.listeners.items.len;
        while (i > 0) {
            i -= 1;
            const item = self.listeners.items[i];
            if (item.key.matches(key) and matchesFn(item, fn_val)) {
                self.emitRemoved(receiver, self.listeners.orderedRemove(i));
                return;
            }
        }
    }
    fn removeAll(self: *EventEmitterObj, receiver: V, key_opt: ?EventKey) void {
        if (self.hasStr("removeListener")) return NodeEventsExtra.removeAllWithMeta(self, receiver, key_opt);
        if (key_opt) |key| {
            var i: usize = 0;
            while (i < self.listeners.items.len) {
                if (self.listeners.items[i].key.matches(key)) self.dropAt(i) else i += 1;
            }
            return;
        }
        for (self.listeners.items) |item| freeItem(item);
        self.listeners.clearRetainingCapacity();
    }
};

pub const NodeEvents = struct {
    const eq = std.mem.eql;
    var next_pair_id: u64 = 1;
    var default_max_listeners: usize = 10;
    fn unwrapEmitterCol(v: V) ?*Collection {
        if (v.isCall()) {
            const p = CallableProps.getProps(v.asCall()) orelse return null;
            if (p.lookup("\x00ee")) |sl| {
                if (sl.*.isCol() and sl.asCol().kind == .event_emitter) return sl.asCol();
            }
            return null;
        }
        if (!v.isCol()) return null;
        if (v.asCol().kind == .event_emitter) return v.asCol();
        if (v.asCol().kind == .object) {
            if (v.asCol().lookup("\x00ee")) |sl| {
                if (sl.*.isCol() and sl.asCol().kind == .event_emitter) return sl.asCol();
            }
        }
        return null;
    }
    fn callBorrowedWithReceiver(cb: Callable, receiver: V, borrowed: []const V) V {
        if (borrowed.len <= 16) {
            var call_args: [16]V = undefined;
            for (borrowed, 0..) |v, i| call_args[i] = v.read();
            return cb.callWithReceiver(receiver, call_args[0..borrowed.len]);
        }
        const call_args = allocator.alloc(V, borrowed.len) catch @panic("out of memory");
        defer allocator.free(call_args);
        for (borrowed, 0..) |v, i| call_args[i] = v.read();
        return cb.callWithReceiver(receiver, call_args);
    }
    fn callBorrowed(cb: Callable, borrowed: []const V) V {
        return callBorrowedWithReceiver(cb, .undef, borrowed);
    }
    fn emitterNew(args: []const V) V {
        if (!use_arc) fail("EventEmitter requires ARC");
        defer Builtins.release(args);
        const ee = EventEmitterObj.create();
        ee.max_listeners = default_max_listeners;
        return Collection.makeEventEmitter(ee);
    }
    fn onceResolveFn(frame: Frame) V {
        const settled = frame.env[1].asCol();
        if (settled.items[0].asBool()) {
            Builtins.release(frame.args);
            return .undef;
        }
        settled.items[0] = boolean(true);
        PromiseBuiltin.resolvePromise(frame.env[0].asCol(), Collection.make(true, frame.args));
        return .undef;
    }
    fn onceErrorFn(frame: Frame) V {
        defer frame.releaseExtra(1);
        const err_val = Builtins.arg(frame.args, 0);
        const settled = frame.env[1].asCol();
        if (settled.items[0].asBool()) {
            err_val.drop();
            return .undef;
        }
        settled.items[0] = boolean(true);
        PromiseBuiltin.rejectPromise(frame.env[0].asCol(), err_val);
        return .undef;
    }
    fn onceAbortFn(frame: Frame) V {
        defer frame.releaseExtra(1);
        const ev = Builtins.arg(frame.args, 0);
        defer ev.drop();
        const settled = frame.env[1].asCol();
        if (settled.items[0].asBool()) return .undef;
        settled.items[0] = boolean(true);
        var reason_v: ?V = null;
        if (ev.isCol() and ev.asCol().kind == .web_event) {
            const tgt = ev.asCol().data.web_event.?.target;
            if (tgt.isCol() and tgt.asCol().kind == .abort_signal) reason_v = tgt.asCol().data.abort_signal.?.reason.read();
        }
        PromiseBuiltin.rejectPromise(frame.env[0].asCol(), reason_v orelse RtHelpers.makeDomError("AbortError", "The operation was aborted", 20));
        return .undef;
    }
    fn rejectTypePromise(p: V, msg: []const u8) V {
        PromiseBuiltin.rejectPromise(p.asCol(), Flow.makeNamedError("TypeError", str(msg)));
        return p;
    }
    fn attachOnceSignal(p_col: *Collection, settled_col: *Collection, opt: V) enum { ok, aborted, invalid } {
        if (opt.isUndef() or opt.isNil()) return .ok;
        if (!opt.isCol() or opt.asCol().kind != .object) return .invalid;
        const sig_slot = opt.asCol().lookup("signal") orelse return .ok;
        if (sig_slot.*.isUndef()) return .ok;
        if (!sig_slot.*.isCol() or sig_slot.asCol().kind != .abort_signal) return .invalid;
        const sig = sig_slot.asCol().data.abort_signal.?;
        if (sig.aborted) {
            PromiseBuiltin.rejectPromise(p_col, sig.reason.read());
            return .aborted;
        }
        const on_abort = Callable.make(onceAbortFn, 1, 0, &.{ p_col.read(), settled_col.read() });
        defer on_abort.drop();
        sig.addListener(sig_slot.asCol(), "abort", on_abort, true);
        return .ok;
    }
    fn onceStatic(args: []const V) V {
        if (!use_arc) fail("events.once requires ARC");
        defer Builtins.release(args);
        const p = Collection.makePromise();
        const tv = Builtins.arg(args, 0);
        const ee_col = unwrapEmitterCol(tv);
        const is_target = tv.isCol() and (tv.asCol().kind == .event_target or tv.asCol().kind == .abort_signal);
        if (args.len < 2 or (ee_col == null and !is_target))
            return rejectTypePromise(p, "The \"emitter\" argument must be an EventEmitter or EventTarget");
        const settled = Collection.make(true, &.{boolean(false)});
        defer settled.drop();
        switch (attachOnceSignal(p.asCol(), settled.asCol(), Builtins.arg(args, 2))) {
            .aborted => return p,
            .invalid => return rejectTypePromise(p, "The \"options.signal\" property must be an instance of AbortSignal"),
            .ok => {},
        }
        const on_ev = Callable.make(onceResolveFn, 0, 0, &.{ p.read(), settled.read() });
        defer on_ev.drop();
        if (ee_col) |target_col| {
            const ee = target_col.data.event_emitter.?;
            const key = EventKey.fromV(args[1]);
            defer key.deinit();
            if (key.isStr("error")) {
                ee.addListener(tv, target_col, key, on_ev, true, false, 0);
            } else {
                const pid = next_pair_id;
                next_pair_id += 1;
                const on_err = Callable.make(onceErrorFn, 1, 0, &.{ p.read(), settled.read() });
                defer on_err.drop();
                ee.addListener(tv, target_col, key, on_ev, true, false, pid);
                if (pending == null) ee.addListener(tv, target_col, EventKey.strRef("error"), on_err, true, false, pid);
            }
            if (pending != null) {
                const err = pending.?;
                ee.removeListener(tv, key, on_ev);
                pending = null;
                PromiseBuiltin.rejectPromise(p.asCol(), err);
            }
        } else {
            const ev_name = RtHelpers.toWebString(args[1]);
            defer allocator.free(ev_name);
            if (tv.asCol().kind == .event_target) tv.asCol().data.event_target.?.addEntry(tv.asCol(), ev_name, on_ev, true) else tv.asCol().data.abort_signal.?.addListener(tv.asCol(), ev_name, on_ev, true);
        }
        return p;
    }
    fn emitterGetProperty(e: *const EventEmitterObj, name: []const u8) V {
        _ = e;
        return NodeEventsExtra.lookupProtoMethod(name);
    }
    const SnapItem = struct { fn_val: V, ev_val: V = .undef, was_once: bool = false, detached: bool = false };
    fn emitKey(e: *EventEmitterObj, receiver: V, key: EventKey, emit_args: []const V) V {
        const guard = receiver.read();
        defer guard.drop();
        if (comptime feat.symbol) if (key.isStr("error") and e.hasKey(EventKey.symRef(91))) {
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
                    if (item.pair_id != 0) purge_ids.append(allocator, item.pair_id) catch @panic("out of memory");
                    const removed = e.listeners.orderedRemove(i);
                    const ev_v = removed.key.toV();
                    removed.key.deinit();
                    snap.append(allocator, .{ .fn_val = removed.fn_val, .ev_val = ev_v, .was_once = true, .detached = removed.detached }) catch @panic("out of memory");
                } else {
                    snap.append(allocator, .{ .fn_val = item.fn_val.read(), .detached = item.detached }) catch @panic("out of memory");
                    i += 1;
                }
            } else i += 1;
        }
        if (purge_ids.items.len > 0) NodeEventsExtra.purgePairs(e, receiver, purge_ids.items);
        if (snap.items.len == 0) {
            if (key.isStr("error") and pending == null) {
                pending = if (emit_args.len > 0 and !emit_args[0].isUndef()) emit_args[0].read() else Flow.makeNamedError("Error", str("Unhandled error"));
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
                const rf = if (it.detached) EventEmitterObj.rehydrateSelf(it.fn_val, receiver, 0) else it.fn_val.read();
                defer rf.drop();
                var pushed = false;
                if (it.detached and EventEmitterObj.active_len < EventEmitterObj.active_maps.len and rf.isCall() and rf.asCall().env != null and it.fn_val.isCall() and it.fn_val.asCall().env != null) {
                    EventEmitterObj.active_maps[EventEmitterObj.active_len] = .{ .active_id = rf.asCall().env.?.id, .det_id = it.fn_val.asCall().env.?.id };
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
    fn emitEvent(e: *EventEmitterObj, receiver: V, args: []const V) V {
        const key = EventKey.fromV(Builtins.arg(args, 0));
        defer key.deinit();
        return emitKey(e, receiver, key, if (args.len > 1) args[1..] else &.{});
    }
    fn eventNamesList(e: *const EventEmitterObj) V {
        var out: std.ArrayList(V) = .empty;
        defer out.deinit(allocator);
        for (e.listeners.items, 0..) |item, idx| {
            var seen = false;
            for (e.listeners.items[0..idx]) |prev| if (prev.key.matches(item.key)) {
                seen = true;
                break;
            };
            if (!seen) out.append(allocator, item.key.toV()) catch @panic("out of memory");
        }
        return Collection.make(true, out.items);
    }
    fn listenersList(e: *const EventEmitterObj, args: []const V) V {
        const key = EventKey.fromV(Builtins.arg(args, 0));
        defer key.deinit();
        var out: std.ArrayList(V) = .empty;
        defer out.deinit(allocator);
        for (e.listeners.items) |item| if (item.key.matches(key)) out.append(allocator, item.fn_val.read()) catch @panic("out of memory");
        return Collection.make(true, out.items);
    }
    fn emitterMethodWithReceiver(comptime name: []const u8, outer_base: V, ee_col: *Collection, args: []const V) V {
        const e = ee_col.data.event_emitter.?;
        const is_add = comptime eq(u8, name, "on") or eq(u8, name, "addListener") or eq(u8, name, "once") or eq(u8, name, "prependListener") or eq(u8, name, "prependOnceListener");
        const is_rm = comptime eq(u8, name, "off") or eq(u8, name, "removeListener");
        if (comptime is_add or is_rm) {
            const cb = Builtins.arg(args, 1);
            if (!cb.isCall()) return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"listener\" argument must be of type function");
            const key = EventKey.fromV(Builtins.arg(args, 0));
            defer key.deinit();
            if (comptime is_add) {
                e.addListener(outer_base, ee_col, key, cb, comptime eq(u8, name, "once") or eq(u8, name, "prependOnceListener"), comptime eq(u8, name, "prependListener") or eq(u8, name, "prependOnceListener"), 0);
            } else e.removeListener(outer_base, key, cb);
            return if (pending != null) .undef else outer_base.read();
        }
        if (comptime eq(u8, name, "removeAllListeners")) {
            if (args.len == 0 or args[0].isUndef()) e.removeAll(outer_base, null) else {
                const key = EventKey.fromV(args[0]);
                defer key.deinit();
                e.removeAll(outer_base, key);
            }
            return if (pending != null) .undef else outer_base.read();
        }
        if (comptime eq(u8, name, "emit")) return emitEvent(e, outer_base, args);
        if (comptime eq(u8, name, "listenerCount")) {
            const key = EventKey.fromV(Builtins.arg(args, 0));
            defer key.deinit();
            const filter_cb = if (args.len > 1 and args[1].isCall()) args[1] else null;
            var count: usize = 0;
            for (e.listeners.items) |item| if (item.key.matches(key) and (filter_cb == null or EventEmitterObj.matchesFn(item, filter_cb.?))) {
                count += 1;
            };
            return Builtins.size(count);
        }
        if (comptime eq(u8, name, "eventNames")) return eventNamesList(e);
        if (comptime eq(u8, name, "listeners") or eq(u8, name, "rawListeners")) return listenersList(e, args);
        if (comptime eq(u8, name, "setMaxListeners")) {
            const val = Builtins.arg(args, 0);
            if (!val.isNum() or std.math.isNan(val.asNum()) or val.asNum() < 0)
                return RtHelpers.throwCodeError("RangeError", "ERR_OUT_OF_RANGE", "The value of \"n\" is out of range. It must be a non-negative number.");
            e.max_listeners = if (std.math.isInf(val.asNum())) std.math.maxInt(usize) else @intFromFloat(@trunc(@min(val.asNum(), 9007199254740991.0)));
            return outer_base.read();
        }
        if (comptime eq(u8, name, "getMaxListeners")) return Builtins.size(e.max_listeners);
        fail("unsupported EventEmitter method");
    }
    fn emitterMethod(comptime name: []const u8, base: V, args: []const V) V {
        return emitterMethodWithReceiver(name, base, base.asCol(), args);
    }
    fn emitterSubMethod(comptime name: []const u8, outer_base: V, ee_v: V, args: []const V) V {
        return emitterMethodWithReceiver(name, outer_base, ee_v.asCol(), args);
    }
};

pub const EventObj = struct {
    ev_type: []u8,
    bubbles: bool,
    cancelable: bool,
    composed: bool,
    default_prevented: bool = false,
    stop_prop: bool = false,
    stop_imm: bool = false,
    is_custom: bool = false,
    detail: V = .undef,
    target: V = .nil,
    current_target: V = .nil,
    target_borrowed: bool = false,
    current_borrowed: bool = false,
    dispatching: bool = false,
    fn create(ev_type: []const u8, bubbles: bool, cancelable: bool, composed: bool, is_custom: bool, detail: V) *EventObj {
        const self = allocator.create(EventObj) catch @panic("out of memory");
        self.* = .{ .ev_type = allocator.dupe(u8, ev_type) catch @panic("out of memory"), .bubbles = bubbles, .cancelable = cancelable, .composed = composed, .is_custom = is_custom, .detail = detail };
        return self;
    }
    fn beginDispatch(self: *EventObj, target: V) void {
        if (!self.target_borrowed) self.target.drop();
        if (!self.current_borrowed) self.current_target.drop();
        self.target = target;
        self.target_borrowed = true;
        self.current_target = target;
        self.current_borrowed = true;
        self.dispatching = true;
        self.stop_prop = false;
        self.stop_imm = false;
    }
    fn endDispatch(self: *EventObj, ev_col: *Collection, target_col: *Collection) void {
        self.dispatching = false;
        self.current_target = .nil;
        self.current_borrowed = false;
        Collection.epoch += 1;
        self.target = if (!target_col.reaches(ev_col)) target_col.read() else .nil;
        self.target_borrowed = false;
    }
    fn deinit(self: *EventObj) void {
        allocator.free(self.ev_type);
        self.detail.drop();
        if (!self.target_borrowed) self.target.drop();
        if (!self.current_borrowed) self.current_target.drop();
        allocator.destroy(self);
    }
    fn clone(self: *const EventObj) *EventObj {
        const copy = create(self.ev_type, self.bubbles, self.cancelable, self.composed, self.is_custom, self.detail.read());
        copy.default_prevented = self.default_prevented;
        copy.stop_prop = self.stop_prop;
        copy.stop_imm = self.stop_imm;
        copy.target = if (self.target_borrowed) .nil else self.target.read();
        copy.current_target = if (self.current_borrowed) .nil else self.current_target.read();
        return copy;
    }
    fn reaches(self: *const EventObj, target: *Collection) bool {
        if (self.detail.storage()) |node| if (node.reaches(target)) return true;
        if (!self.target_borrowed) if (self.target.storage()) |node| if (node.reaches(target)) return true;
        if (!self.current_borrowed) if (self.current_target.storage()) |node| if (node.reaches(target)) return true;
        return false;
    }
};

pub const EventTargetObj = struct {
    const Entry = struct { ev_type: []u8, listener: V, once: bool };
    entries: std.ArrayList(Entry) = .empty,
    fn create() *EventTargetObj {
        const self = allocator.create(EventTargetObj) catch @panic("out of memory");
        self.* = .{};
        return self;
    }
    fn deinit(self: *EventTargetObj) void {
        for (self.entries.items) |item| {
            allocator.free(item.ev_type);
            item.listener.drop();
        }
        self.entries.deinit(allocator);
        allocator.destroy(self);
    }
    fn reaches(self: *const EventTargetObj, target: *Collection) bool {
        for (self.entries.items) |item| if (item.listener.storage()) |node| if (node.reaches(target)) return true;
        return false;
    }
    fn addEntry(self: *EventTargetObj, owner: *Collection, ev_type: []const u8, listener: V, once_flag: bool) void {
        for (self.entries.items) |item| if (std.mem.eql(u8, item.ev_type, ev_type) and V.same(item.listener, listener)) return;
        if (listener.storage()) |node| {
            Collection.epoch += 1;
            if (node.reaches(owner)) fail("cyclic reference");
        }
        self.entries.append(allocator, .{ .ev_type = allocator.dupe(u8, ev_type) catch @panic("out of memory"), .listener = listener.read(), .once = once_flag }) catch @panic("out of memory");
    }
    fn dropAt(self: *EventTargetObj, idx: usize) void {
        const removed = self.entries.orderedRemove(idx);
        allocator.free(removed.ev_type);
        removed.listener.drop();
    }
    fn removeEntry(self: *EventTargetObj, ev_type: []const u8, listener: V) void {
        for (self.entries.items, 0..) |item, i| {
            if (std.mem.eql(u8, item.ev_type, ev_type) and V.same(item.listener, listener)) return self.dropAt(i);
        }
    }
};

pub const WebEventsBuiltin = struct {
    const eq = std.mem.eql;
    fn eventNew(args: []const V, is_custom: bool) V {
        defer Builtins.release(args);
        if (args.len < 1) return Flow.throwError("TypeError", if (is_custom) "CustomEvent constructor requires at least 1 argument" else "Event constructor requires at least 1 argument");
        const ev_type = RtHelpers.toWebString(args[0]);
        defer allocator.free(ev_type);
        var bubbles = false;
        var cancelable = false;
        var composed = false;
        var detail: V = if (is_custom) .nil else .undef;
        const init_v = Builtins.arg(args, 1);
        if (!init_v.isUndef() and !init_v.isNil()) {
            if (!init_v.isCol() or init_v.asCol().kind != .object) return Flow.throwError("TypeError", "EventInit must be an object");
            const obj = init_v.asCol();
            if (obj.lookup("bubbles")) |s| bubbles = s.truthy();
            if (obj.lookup("cancelable")) |s| cancelable = s.truthy();
            if (obj.lookup("composed")) |s| composed = s.truthy();
            if (is_custom) if (obj.lookup("detail")) |s| if (!s.*.isUndef()) {
                detail = s.read();
            };
        }
        return Collection.makeWebEvent(EventObj.create(ev_type, bubbles, cancelable, composed, is_custom, detail));
    }
    fn eventGetProperty(ev: *const EventObj, name: []const u8) V {
        if (eq(u8, name, "type")) return String.adopt(allocator.dupe(u8, ev.ev_type) catch @panic("out of memory"));
        inline for (.{ .{ "bubbles", "bubbles" }, .{ "cancelable", "cancelable" }, .{ "composed", "composed" }, .{ "defaultPrevented", "default_prevented" }, .{ "cancelBubble", "stop_prop" } }) |sp| if (eq(u8, name, sp[0])) return boolean(@field(ev, sp[1]));
        if (eq(u8, name, "detail")) return if (ev.is_custom) ev.detail.read() else .undef;
        if (eq(u8, name, "target")) return ev.target.read();
        if (eq(u8, name, "currentTarget")) return ev.current_target.read();
        if (eq(u8, name, "preventDefault") or eq(u8, name, "stopPropagation") or eq(u8, name, "stopImmediatePropagation")) fail("Event methods require direct calls");
        return .undef;
    }
    fn eventMethod(comptime name: []const u8, base: V, args: []const V) V {
        _ = args;
        const ev = base.asCol().data.web_event.?;
        if (comptime eq(u8, name, "preventDefault")) {
            if (!use_arc) fail("Event mutation requires ARC");
            if (ev.cancelable) ev.default_prevented = true;
            return .undef;
        }
        if (comptime eq(u8, name, "stopPropagation") or eq(u8, name, "stopImmediatePropagation")) {
            if (!use_arc) fail("Event mutation requires ARC");
            ev.stop_prop = true;
            if (comptime eq(u8, name, "stopImmediatePropagation")) ev.stop_imm = true;
            return .undef;
        }
        fail("unsupported Event method");
    }
    fn targetNew(args: []const V) V {
        if (!use_arc) fail("EventTarget requires ARC");
        defer Builtins.release(args);
        return Collection.makeEventTarget(EventTargetObj.create());
    }
    fn targetGetProperty(t: *const EventTargetObj, name: []const u8) V {
        _ = t;
        if (eq(u8, name, "addEventListener") or eq(u8, name, "removeEventListener") or eq(u8, name, "dispatchEvent")) fail("EventTarget methods require direct calls");
        return .undef;
    }
    fn parseOnceOption(opt: V) bool {
        if (opt.isCol() and opt.asCol().kind == .object) if (opt.asCol().lookup("once")) |slot| return slot.truthy();
        return false;
    }
    fn isOptionSignalAborted(opt: V) bool {
        if (opt.isCol() and opt.asCol().kind == .object) if (opt.asCol().lookup("signal")) |s| if (s.*.isCol() and s.asCol().kind == .abort_signal) return s.asCol().data.abort_signal.?.aborted;
        return false;
    }
    fn dispatchOnTarget(base: V, t: *EventTargetObj, args: []const V) V {
        if (args.len < 1 or !args[0].isCol() or args[0].asCol().kind != .web_event) return Flow.throwError("TypeError", "EventTarget.dispatchEvent requires an Event argument");
        const ev_col = args[0].asCol();
        const ev = ev_col.data.web_event.?;
        if (ev.dispatching) return Flow.throwError("InvalidStateError", "The event is already being dispatched.");
        ev.beginDispatch(base);
        defer ev.endDispatch(ev_col, base.asCol());
        var snap: std.ArrayList(V) = .empty;
        defer snap.deinit(allocator);
        var i: usize = 0;
        while (i < t.entries.items.len) {
            const item = t.entries.items[i];
            if (eq(u8, item.ev_type, ev.ev_type)) {
                snap.append(allocator, item.listener.read()) catch @panic("out of memory");
                if (item.once) t.dropAt(i) else i += 1;
            } else i += 1;
        }
        for (snap.items) |cb| {
            if (pending == null and !ev.stop_imm) NodeEvents.callBorrowed(cb.asCall(), &.{args[0]}).drop();
            cb.drop();
        }
        return boolean(!ev.default_prevented);
    }
    fn targetMethod(comptime name: []const u8, base: V, args: []const V) V {
        const t = base.asCol().data.event_target.?;
        if (comptime eq(u8, name, "addEventListener")) {
            if (args.len < 2) return Flow.throwError("TypeError", "EventTarget.addEventListener requires at least 2 arguments");
            if (args[1].isNil() or args[1].isUndef()) return .undef;
            if (!args[1].isCall()) return Flow.throwError("TypeError", "EventTarget listener must be a function");
            const opt = Builtins.arg(args, 2);
            if (isOptionSignalAborted(opt)) return .undef;
            const ev_type = RtHelpers.toWebString(args[0]);
            defer allocator.free(ev_type);
            t.addEntry(base.asCol(), ev_type, args[1], parseOnceOption(opt));
            return .undef;
        }
        if (comptime eq(u8, name, "removeEventListener")) {
            if (args.len < 2) return Flow.throwError("TypeError", "EventTarget.removeEventListener requires at least 2 arguments");
            if (!args[1].isCall()) return .undef;
            const ev_type = RtHelpers.toWebString(args[0]);
            defer allocator.free(ev_type);
            t.removeEntry(ev_type, args[1]);
            return .undef;
        }
        if (comptime eq(u8, name, "dispatchEvent")) return dispatchOnTarget(base, t, args);
        fail("unsupported EventTarget method");
    }
};
