// Native node:events (EventEmitter, once) and WHATWG Event, CustomEvent, EventTarget runtime.
const EventEmitterObj = struct {
    const Listener = struct { event: []u8, fn_val: V, once: bool, pair_id: u64 = 0 };

    listeners: std.ArrayList(Listener) = .empty,
    max_listeners: usize = 10,

    fn create() *EventEmitterObj {
        const self = allocator.create(EventEmitterObj) catch @panic("out of memory");
        self.* = .{};
        return self;
    }
    fn freeItem(item: Listener) void {
        allocator.free(item.event);
        item.fn_val.drop();
    }
    fn deinit(self: *EventEmitterObj) void {
        for (self.listeners.items) |item| freeItem(item);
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
    fn addListener(self: *EventEmitterObj, owner: *Collection, ev_name: []const u8, fn_val: V, once_flag: bool, prepend: bool, pair_id: u64) void {
        if (fn_val.storage()) |node| {
            Collection.epoch += 1;
            if (node.reaches(owner)) fail("cyclic reference");
        }
        const item = Listener{ .event = allocator.dupe(u8, ev_name) catch @panic("out of memory"), .fn_val = fn_val.read(), .once = once_flag, .pair_id = pair_id };
        if (prepend) {
            self.listeners.insert(allocator, 0, item) catch @panic("out of memory");
        } else {
            self.listeners.append(allocator, item) catch @panic("out of memory");
        }
    }
    fn removeListener(self: *EventEmitterObj, ev_name: []const u8, fn_val: V) void {
        var i = self.listeners.items.len;
        while (i > 0) {
            i -= 1;
            const item = self.listeners.items[i];
            if (std.mem.eql(u8, item.event, ev_name) and V.same(item.fn_val, fn_val)) {
                self.dropAt(i);
                return;
            }
        }
    }
    fn removeAll(self: *EventEmitterObj, ev_opt: ?[]const u8) void {
        if (ev_opt) |ev_name| {
            var i: usize = 0;
            while (i < self.listeners.items.len) {
                if (std.mem.eql(u8, self.listeners.items[i].event, ev_name)) {
                    self.dropAt(i);
                } else {
                    i += 1;
                }
            }
            return;
        }
        for (self.listeners.items) |item| freeItem(item);
        self.listeners.clearRetainingCapacity();
    }
    fn purgePairs(self: *EventEmitterObj, pair_ids: []const u64) void {
        var i: usize = 0;
        while (i < self.listeners.items.len) {
            const pid = self.listeners.items[i].pair_id;
            if (pid != 0 and std.mem.indexOfScalar(u64, pair_ids, pid) != null) {
                self.dropAt(i);
            } else {
                i += 1;
            }
        }
    }
};

const NodeEvents = struct {
    const eq = std.mem.eql;
    var next_pair_id: u64 = 1;
    var default_max_listeners: usize = 10;

    fn unwrapEmitterCol(v: V) ?*Collection {
        if (v == .callable) {
            const p = CallableProps.getProps(v.callable) orelse return null;
            if (p.lookup("\x00ee")) |sl| {
                if (sl.* == .collection and sl.collection.kind == .event_emitter) return sl.collection;
            }
            return null;
        }
        if (v != .collection) return null;
        if (v.collection.kind == .event_emitter) return v.collection;
        if (v.collection.kind == .object) {
            if (v.collection.lookup("\x00ee")) |sl| {
                if (sl.* == .collection and sl.collection.kind == .event_emitter) return sl.collection;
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
        const settled = frame.env[1].collection;
        if (settled.items[0].boolean) {
            Builtins.release(frame.args);
            return .undef;
        }
        settled.items[0] = boolean(true);
        PromiseBuiltin.resolvePromise(frame.env[0].collection, Collection.make(true, frame.args));
        return .undef;
    }
    fn onceErrorFn(frame: Frame) V {
        defer frame.releaseExtra(1);
        const err_val = Builtins.arg(frame.args, 0);
        const settled = frame.env[1].collection;
        if (settled.items[0].boolean) {
            err_val.drop();
            return .undef;
        }
        settled.items[0] = boolean(true);
        PromiseBuiltin.rejectPromise(frame.env[0].collection, err_val);
        return .undef;
    }
    fn onceAbortFn(frame: Frame) V {
        defer frame.releaseExtra(1);
        const ev = Builtins.arg(frame.args, 0);
        defer ev.drop();
        const settled = frame.env[1].collection;
        if (settled.items[0].boolean) return .undef;
        settled.items[0] = boolean(true);
        var reason_v: ?V = null;
        if (ev == .collection and ev.collection.kind == .web_event) {
            const tgt = ev.collection.web_event.?.target;
            if (tgt == .collection and tgt.collection.kind == .abort_signal) reason_v = tgt.collection.abort_signal.?.reason.read();
        }
        PromiseBuiltin.rejectPromise(frame.env[0].collection, reason_v orelse RtHelpers.makeDomError("AbortError", "The operation was aborted", 20));
        return .undef;
    }
    fn rejectTypePromise(p: V, msg: []const u8) V {
        PromiseBuiltin.rejectPromise(p.collection, Flow.makeNamedError("TypeError", str(msg)));
        return p;
    }
    fn attachOnceSignal(p_col: *Collection, settled_col: *Collection, opt: V) enum { ok, aborted, invalid } {
        if (opt == .undef or opt == .nil) return .ok;
        if (opt != .collection or opt.collection.kind != .object) return .invalid;
        const sig_slot = opt.collection.lookup("signal") orelse return .ok;
        if (sig_slot.* == .undef) return .ok;
        if (sig_slot.* != .collection or sig_slot.collection.kind != .abort_signal) return .invalid;
        const sig = sig_slot.collection.abort_signal.?;
        if (sig.aborted) {
            PromiseBuiltin.rejectPromise(p_col, sig.reason.read());
            return .aborted;
        }
        const on_abort = Callable.make(onceAbortFn, 1, 0, &.{ p_col.read(), settled_col.read() });
        defer on_abort.drop();
        sig.addListener(sig_slot.collection, "abort", on_abort, true);
        return .ok;
    }
    fn onceStatic(args: []const V) V {
        if (!use_arc) fail("events.once requires ARC");
        defer Builtins.release(args);
        const p = Collection.makePromise();
        const tv = Builtins.arg(args, 0);
        const ee_col = unwrapEmitterCol(tv);
        const is_target = tv == .collection and (tv.collection.kind == .event_target or tv.collection.kind == .abort_signal);
        if (args.len < 2 or (ee_col == null and !is_target))
            return rejectTypePromise(p, "The \"emitter\" argument must be an EventEmitter or EventTarget");
        const settled = Collection.make(true, &.{boolean(false)});
        defer settled.drop();
        switch (attachOnceSignal(p.collection, settled.collection, Builtins.arg(args, 2))) {
            .aborted => return p,
            .invalid => return rejectTypePromise(p, "The \"options.signal\" property must be an instance of AbortSignal"),
            .ok => {},
        }
        const ev_name = RtHelpers.toWebString(args[1]);
        defer allocator.free(ev_name);
        const on_ev = Callable.make(onceResolveFn, 0, 0, &.{ p.read(), settled.read() });
        defer on_ev.drop();
        if (ee_col) |target_col| {
            const ee = target_col.event_emitter.?;
            if (eq(u8, ev_name, "error")) {
                ee.addListener(target_col, ev_name, on_ev, true, false, 0);
            } else {
                const pid = next_pair_id;
                next_pair_id += 1;
                const on_err = Callable.make(onceErrorFn, 1, 0, &.{ p.read(), settled.read() });
                defer on_err.drop();
                ee.addListener(target_col, ev_name, on_ev, true, false, pid);
                ee.addListener(target_col, "error", on_err, true, false, pid);
            }
        } else if (tv.collection.kind == .event_target) {
            tv.collection.event_target.?.addEntry(tv.collection, ev_name, on_ev, true);
        } else tv.collection.abort_signal.?.addListener(tv.collection, ev_name, on_ev, true);
        return p;
    }
    fn emitterGetProperty(e: *const EventEmitterObj, name: []const u8) V {
        _ = e;
        return NodeEventsExtra.lookupProtoMethod(name);
    }
    fn emitEvent(e: *EventEmitterObj, receiver: V, args: []const V) V {
        const guard = receiver.read();
        defer guard.drop();
        const ev_name = RtHelpers.toWebString(Builtins.arg(args, 0));
        defer allocator.free(ev_name);
        var snap: std.ArrayList(V) = .empty;
        defer snap.deinit(allocator);
        var purge_ids: std.ArrayList(u64) = .empty;
        defer purge_ids.deinit(allocator);
        var i: usize = 0;
        while (i < e.listeners.items.len) {
            const item = e.listeners.items[i];
            if (eq(u8, item.event, ev_name)) {
                snap.append(allocator, item.fn_val.read()) catch @panic("out of memory");
                if (item.once) {
                    if (item.pair_id != 0) purge_ids.append(allocator, item.pair_id) catch @panic("out of memory");
                    e.dropAt(i);
                } else {
                    i += 1;
                }
            } else {
                i += 1;
            }
        }
        if (purge_ids.items.len > 0) e.purgePairs(purge_ids.items);
        if (snap.items.len == 0) {
            if (eq(u8, ev_name, "error")) {
                pending = if (args.len > 1 and args[1] != .undef) args[1].read() else Flow.makeNamedError("Error", str("Unhandled error"));
            }
            return boolean(false);
        }
        const emit_args = if (args.len > 1) args[1..] else &.{};
        for (snap.items) |cb| {
            if (pending == null) callBorrowedWithReceiver(cb.callable, receiver, emit_args).drop();
            cb.drop();
        }
        return boolean(true);
    }
    fn eventNamesList(e: *const EventEmitterObj) V {
        var out: std.ArrayList(V) = .empty;
        defer out.deinit(allocator);
        for (e.listeners.items) |item| {
            var seen = false;
            for (out.items) |existing| if (eq(u8, existing.str.bytes, item.event)) {
                seen = true;
                break;
            };
            if (!seen) out.append(allocator, String.adopt(allocator.dupe(u8, item.event) catch @panic("out of memory"))) catch @panic("out of memory");
        }
        return Collection.make(true, out.items);
    }
    fn listenersList(e: *const EventEmitterObj, args: []const V) V {
        const ev_name = RtHelpers.toWebString(Builtins.arg(args, 0));
        defer allocator.free(ev_name);
        var out: std.ArrayList(V) = .empty;
        defer out.deinit(allocator);
        for (e.listeners.items) |item| if (eq(u8, item.event, ev_name)) out.append(allocator, item.fn_val.read()) catch @panic("out of memory");
        return Collection.make(true, out.items);
    }
    fn emitterMethod(comptime name: []const u8, base: V, args: []const V) V {
        const e = base.collection.event_emitter.?;
        const is_add = comptime eq(u8, name, "on") or eq(u8, name, "addListener") or eq(u8, name, "once") or eq(u8, name, "prependListener") or eq(u8, name, "prependOnceListener");
        const is_rm = comptime eq(u8, name, "off") or eq(u8, name, "removeListener");
        if (comptime is_add or is_rm) {
            const cb = Builtins.arg(args, 1);
            if (cb != .callable) return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"listener\" argument must be of type function");
            const ev_name = RtHelpers.toWebString(Builtins.arg(args, 0));
            defer allocator.free(ev_name);
            if (comptime is_add) {
                e.addListener(base.collection, ev_name, cb, comptime eq(u8, name, "once") or eq(u8, name, "prependOnceListener"), comptime eq(u8, name, "prependListener") or eq(u8, name, "prependOnceListener"), 0);
            } else e.removeListener(ev_name, cb);
            return base.read();
        }
        if (comptime eq(u8, name, "removeAllListeners")) {
            if (args.len == 0 or args[0] == .undef) {
                e.removeAll(null);
            } else {
                const ev_name = RtHelpers.toWebString(args[0]);
                defer allocator.free(ev_name);
                e.removeAll(ev_name);
            }
            return base.read();
        }
        if (comptime eq(u8, name, "emit")) return emitEvent(e, base, args);
        if (comptime eq(u8, name, "listenerCount")) {
            const ev_name = RtHelpers.toWebString(Builtins.arg(args, 0));
            defer allocator.free(ev_name);
            const filter_cb = if (args.len > 1 and args[1] == .callable) args[1] else null;
            var count: usize = 0;
            for (e.listeners.items) |item| if (eq(u8, item.event, ev_name) and (filter_cb == null or V.same(item.fn_val, filter_cb.?))) {
                count += 1;
            };
            return Builtins.size(count);
        }
        if (comptime eq(u8, name, "eventNames")) return eventNamesList(e);
        if (comptime eq(u8, name, "listeners") or eq(u8, name, "rawListeners")) return listenersList(e, args);
        if (comptime eq(u8, name, "setMaxListeners")) {
            const val = Builtins.arg(args, 0);
            if (val != .num or std.math.isNan(val.num) or val.num < 0) {
                return RtHelpers.throwCodeError("RangeError", "ERR_OUT_OF_RANGE", "The value of \"n\" is out of range. It must be a non-negative number.");
            }
            e.max_listeners = if (std.math.isInf(val.num)) std.math.maxInt(usize) else @intFromFloat(@trunc(@min(val.num, 9007199254740991.0)));
            return base.read();
        }
        if (comptime eq(u8, name, "getMaxListeners")) return Builtins.size(e.max_listeners);
        fail("unsupported EventEmitter method");
    }
    fn emitterSubMethod(comptime name: []const u8, outer_base: V, ee_v: V, args: []const V) V {
        if (comptime eq(u8, name, "emit")) return emitEvent(ee_v.collection.event_emitter.?, outer_base, args);
        const res = emitterMethod(name, ee_v, args);
        if (res == .collection and res.collection.id == ee_v.collection.id) {
            res.drop();
            return outer_base.read();
        }
        return res;
    }
};

const EventObj = struct {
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

const EventTargetObj = struct {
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

const WebEventsBuiltin = struct {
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
        if (init_v != .undef and init_v != .nil) {
            if (init_v != .collection or init_v.collection.kind != .object) return Flow.throwError("TypeError", "EventInit must be an object");
            const obj = init_v.collection;
            if (obj.lookup("bubbles")) |s| bubbles = s.truthy();
            if (obj.lookup("cancelable")) |s| cancelable = s.truthy();
            if (obj.lookup("composed")) |s| composed = s.truthy();
            if (is_custom) if (obj.lookup("detail")) |s| if (s.* != .undef) {
                detail = s.read();
            };
        }
        return Collection.makeWebEvent(EventObj.create(ev_type, bubbles, cancelable, composed, is_custom, detail));
    }
    fn eventGetProperty(ev: *const EventObj, name: []const u8) V {
        if (eq(u8, name, "type")) return String.adopt(allocator.dupe(u8, ev.ev_type) catch @panic("out of memory"));
        if (eq(u8, name, "bubbles")) return boolean(ev.bubbles);
        if (eq(u8, name, "cancelable")) return boolean(ev.cancelable);
        if (eq(u8, name, "composed")) return boolean(ev.composed);
        if (eq(u8, name, "defaultPrevented")) return boolean(ev.default_prevented);
        if (eq(u8, name, "cancelBubble")) return boolean(ev.stop_prop);
        if (eq(u8, name, "detail")) return if (ev.is_custom) ev.detail.read() else .undef;
        if (eq(u8, name, "target")) return ev.target.read();
        if (eq(u8, name, "currentTarget")) return ev.current_target.read();
        if (eq(u8, name, "preventDefault") or eq(u8, name, "stopPropagation") or eq(u8, name, "stopImmediatePropagation")) fail("Event methods require direct calls");
        return .undef;
    }
    fn eventMethod(comptime name: []const u8, base: V, args: []const V) V {
        _ = args;
        const ev = base.collection.web_event.?;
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
        if (opt == .collection and opt.collection.kind == .object) if (opt.collection.lookup("once")) |slot| return slot.truthy();
        return false;
    }
    fn isOptionSignalAborted(opt: V) bool {
        if (opt == .collection and opt.collection.kind == .object) {
            if (opt.collection.lookup("signal")) |slot| {
                if (slot.* == .collection and slot.collection.kind == .abort_signal) return slot.collection.abort_signal.?.aborted;
            }
        }
        return false;
    }
    fn dispatchOnTarget(base: V, t: *EventTargetObj, args: []const V) V {
        if (args.len < 1 or args[0] != .collection or args[0].collection.kind != .web_event) return Flow.throwError("TypeError", "EventTarget.dispatchEvent requires an Event argument");
        const ev_col = args[0].collection;
        const ev = ev_col.web_event.?;
        if (ev.dispatching) return Flow.throwError("InvalidStateError", "The event is already being dispatched.");
        ev.beginDispatch(base);
        defer ev.endDispatch(ev_col, base.collection);
        var snap: std.ArrayList(V) = .empty;
        defer snap.deinit(allocator);
        var i: usize = 0;
        while (i < t.entries.items.len) {
            const item = t.entries.items[i];
            if (eq(u8, item.ev_type, ev.ev_type)) {
                snap.append(allocator, item.listener.read()) catch @panic("out of memory");
                if (item.once) {
                    t.dropAt(i);
                } else {
                    i += 1;
                }
            } else {
                i += 1;
            }
        }
        for (snap.items) |cb| {
            if (pending == null and !ev.stop_imm) NodeEvents.callBorrowed(cb.callable, &.{args[0]}).drop();
            cb.drop();
        }
        return boolean(!ev.default_prevented);
    }
    fn targetMethod(comptime name: []const u8, base: V, args: []const V) V {
        const t = base.collection.event_target.?;
        if (comptime eq(u8, name, "addEventListener")) {
            if (args.len < 2) return Flow.throwError("TypeError", "EventTarget.addEventListener requires at least 2 arguments");
            if (args[1] == .nil or args[1] == .undef) return .undef;
            if (args[1] != .callable) return Flow.throwError("TypeError", "EventTarget listener must be a function");
            const opt = Builtins.arg(args, 2);
            if (isOptionSignalAborted(opt)) return .undef;
            const ev_type = RtHelpers.toWebString(args[0]);
            defer allocator.free(ev_type);
            t.addEntry(base.collection, ev_type, args[1], parseOnceOption(opt));
            return .undef;
        }
        if (comptime eq(u8, name, "removeEventListener")) {
            if (args.len < 2) return Flow.throwError("TypeError", "EventTarget.removeEventListener requires at least 2 arguments");
            if (args[1] != .callable) return .undef;
            const ev_type = RtHelpers.toWebString(args[0]);
            defer allocator.free(ev_type);
            t.removeEntry(ev_type, args[1]);
            return .undef;
        }
        if (comptime eq(u8, name, "dispatchEvent")) return dispatchOnTarget(base, t, args);
        fail("unsupported EventTarget method");
    }
};
