// Native node:events extra helpers: EventKey, meta-event removal, getEventListeners, setMaxListeners, addAbortListener, and on.
const EventKey = struct {
    name: []const u8 = "",
    owned: bool = false,
    sym_id: u64 = 0,
    sym_val: V = .undef,

    fn fromV(v: V) EventKey {
        if (comptime feat.symbol) {
            if (v == .collection and v.collection.kind == .symbol)
                return .{ .sym_id = v.collection.data.symbol.?.id, .sym_val = v.read() };
        }
        if (v == .str) return .{ .name = v.str.bytes };
        return .{ .name = RtHelpers.toWebString(v), .owned = true };
    }
    fn strRef(s: []const u8) EventKey {
        return .{ .name = s };
    }
    fn symRef(id: u64) EventKey {
        return .{ .sym_id = id };
    }
    fn deinit(self: EventKey) void {
        if (self.owned) allocator.free(self.name);
        if (self.sym_id != 0) self.sym_val.drop();
    }
    fn clone(self: EventKey) EventKey {
        if (self.sym_id != 0) return .{ .sym_id = self.sym_id, .sym_val = self.sym_val.read() };
        return .{ .name = allocator.dupe(u8, self.name) catch @panic("out of memory"), .owned = true };
    }
    fn matches(self: EventKey, other: EventKey) bool {
        if (self.sym_id != 0 or other.sym_id != 0) return self.sym_id == other.sym_id;
        return std.mem.eql(u8, self.name, other.name);
    }
    fn isStr(self: EventKey, s: []const u8) bool {
        return self.sym_id == 0 and std.mem.eql(u8, self.name, s);
    }
    fn toV(self: EventKey) V {
        if (self.sym_id != 0) return self.sym_val.read();
        return RtHelpers.makeStr(self.name);
    }
};

const NodeEventsExtra = struct {
    const eq = std.mem.eql;

    fn errArg(msg: []const u8) V {
        return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", msg);
    }
    fn removeAllWithMeta(e: *EventEmitterObj, receiver: V, key_opt: ?EventKey) void {
        if (key_opt) |key| {
            var snap: std.ArrayList(V) = .empty;
            defer {
                for (snap.items) |f| f.drop();
                snap.deinit(allocator);
            }
            var i = e.listeners.items.len;
            while (i > 0) {
                i -= 1;
                if (e.listeners.items[i].key.matches(key))
                    snap.append(allocator, e.listeners.items[i].fn_val.read()) catch @panic("out of memory");
            }
            for (snap.items) |f| if (pending == null) e.removeListener(receiver, key, f);
            return;
        }
        var keys: std.ArrayList(EventKey) = .empty;
        defer {
            for (keys.items) |k| k.deinit();
            keys.deinit(allocator);
        }
        for (e.listeners.items) |item| {
            if (item.key.isStr("removeListener")) continue;
            var seen = false;
            for (keys.items) |existing| if (existing.matches(item.key)) {
                seen = true;
                break;
            };
            if (!seen) keys.append(allocator, item.key.clone()) catch @panic("out of memory");
        }
        for (keys.items) |k| if (k.sym_id == 0 and pending == null) removeAllWithMeta(e, receiver, k);
        for (keys.items) |k| if (k.sym_id != 0 and pending == null) removeAllWithMeta(e, receiver, k);
        if (pending == null) removeAllWithMeta(e, receiver, EventKey.strRef("removeListener"));
        if (pending == null) {
            for (e.listeners.items) |item| EventEmitterObj.freeItem(item);
            e.listeners.clearRetainingCapacity();
        }
    }
    fn purgePairs(e: *EventEmitterObj, receiver: V, pair_ids: []const u64) void {
        var removed: std.ArrayList(EventEmitterObj.Listener) = .empty;
        defer {
            for (removed.items) |it| EventEmitterObj.freeItem(it);
            removed.deinit(allocator);
        }
        var i: usize = 0;
        while (i < e.listeners.items.len) {
            const pid = e.listeners.items[i].pair_id;
            if (pid != 0 and std.mem.indexOfScalar(u64, pair_ids, pid) != null) {
                const it = e.listeners.orderedRemove(i);
                if (e.hasStr("removeListener")) removed.append(allocator, it) catch @panic("out of memory") else EventEmitterObj.freeItem(it);
            } else i += 1;
        }
        for (removed.items) |it| if (pending == null and e.hasStr("removeListener")) {
            const ev_v = it.key.toV();
            defer ev_v.drop();
            _ = NodeEvents.emitKey(e, receiver, EventKey.strRef("removeListener"), &.{ ev_v, it.fn_val });
        };
    }
    fn getEventListeners(args: []const V) V {
        defer Builtins.release(args);
        const tv = Builtins.arg(args, 0);
        const ee_col = NodeEvents.unwrapEmitterCol(tv);
        const is_target = tv == .collection and (tv.collection.kind == .event_target or tv.collection.kind == .abort_signal);
        if (ee_col == null and !is_target)
            return errArg("The \"emitter\" argument must be an instance of EventEmitter or EventTarget");
        if (ee_col) |ec| return NodeEvents.listenersList(ec.data.event_emitter.?, if (args.len > 1) args[1..] else &.{});
        const ev_name = RtHelpers.toWebString(Builtins.arg(args, 1));
        defer allocator.free(ev_name);
        var out: std.ArrayList(V) = .empty;
        defer out.deinit(allocator);
        if (tv.collection.kind == .event_target) {
            for (tv.collection.data.event_target.?.entries.items) |item| {
                if (eq(u8, item.ev_type, ev_name)) out.append(allocator, item.listener.read()) catch @panic("out of memory");
            }
        } else {
            for (tv.collection.data.abort_signal.?.listeners.items) |item| {
                if (eq(u8, item.ev_type, ev_name)) out.append(allocator, item.listener.read()) catch @panic("out of memory");
            }
        }
        return Collection.make(true, out.items);
    }
    fn setMaxListeners(args: []const V) V {
        defer Builtins.release(args);
        var n_val: f64 = 10.0;
        if (args.len > 0 and args[0] != .undef) {
            if (args[0] != .num or std.math.isNan(args[0].num) or args[0].num < 0.0)
                return RtHelpers.throwCodeError("RangeError", "ERR_OUT_OF_RANGE", "The value of \"n\" is out of range. It must be a non-negative number.");
            n_val = args[0].num;
        }
        const max_val: usize = if (std.math.isInf(n_val)) std.math.maxInt(usize) else @intFromFloat(@trunc(@min(n_val, 9007199254740991.0)));
        if (args.len <= 1) {
            NodeEvents.default_max_listeners = max_val;
            return .undef;
        }
        for (args[1..]) |target| {
            if (NodeEvents.unwrapEmitterCol(target)) |ec| {
                ec.data.event_emitter.?.max_listeners = max_val;
            } else if (target == .collection and (target.collection.kind == .event_target or target.collection.kind == .abort_signal)) {
                // EventTarget and AbortSignal do not cap listener counts.
            } else return errArg("The \"eventTarget\" argument must be an instance of EventTarget or EventEmitter");
        }
        return .undef;
    }
    fn getDefaultMaxListeners(args: []const V) V {
        defer Builtins.release(args);
        return Builtins.size(NodeEvents.default_max_listeners);
    }
    fn getMaxListeners(args: []const V) V {
        defer Builtins.release(args);
        const tv = Builtins.arg(args, 0);
        if (NodeEvents.unwrapEmitterCol(tv)) |ec| return Builtins.size(ec.data.event_emitter.?.max_listeners);
        if (tv == .collection and (tv.collection.kind == .event_target or tv.collection.kind == .abort_signal))
            return Builtins.size(NodeEvents.default_max_listeners);
        return errArg("The \"emitter\" argument must be an instance of EventEmitter or EventTarget");
    }
    fn listenerCountStatic(args: []const V) V {
        defer Builtins.release(args);
        const ee_col = NodeEvents.unwrapEmitterCol(Builtins.arg(args, 0)) orelse
            return errArg("The \"emitter\" argument must be an instance of EventEmitter");
        return NodeEvents.emitterMethod("listenerCount", .{ .collection = ee_col }, args[1..]);
    }
    fn errorMonitor(args: []const V) V {
        defer Builtins.release(args);
        if (comptime feat.symbol) return SymbolRuntime.makeWellKnown(91, "events.errorMonitor");
        return str("events.errorMonitor");
    }
    fn captureRejectionSymbol(args: []const V) V {
        defer Builtins.release(args);
        if (comptime feat.symbol) return SymbolRuntime.forKey(&.{str("nodejs.rejection")});
        return str("nodejs.rejection");
    }
    fn captureRejectionsVal(args: []const V) V {
        defer Builtins.release(args);
        return boolean(false);
    }
    fn disposeAbortThunk(frame: Frame) V {
        defer Builtins.release(frame.args);
        if (frame.env.len < 2) return .undef;
        const sig_v = frame.env[0];
        if (sig_v == .collection and sig_v.collection.kind == .abort_signal) {
            sig_v.collection.data.abort_signal.?.removeListener("abort", frame.env[1]);
        }
        return .undef;
    }
    fn makeDisposable(dispose_fn: V) V {
        if (comptime feat.symbol) {
            const sym = SymbolRuntime.makeWellKnown(SymbolRuntime.DISPOSE_ID, "Symbol.dispose");
            return Collection.make(false, &.{ sym, dispose_fn });
        }
        dispose_fn.drop();
        return Collection.make(false, &.{});
    }
    fn noopDispose(frame: Frame) V {
        defer Builtins.release(frame.args);
        return .undef;
    }
    fn addAbortListener(args: []const V) V {
        if (!use_arc) fail("events.addAbortListener requires ARC");
        defer Builtins.release(args);
        const sig_v = Builtins.arg(args, 0);
        if (sig_v != .collection or sig_v.collection.kind != .abort_signal)
            return errArg("The \"signal\" argument must be an instance of AbortSignal");
        const cb = Builtins.arg(args, 1);
        if (cb != .callable) return errArg("The \"listener\" argument must be of type function");
        const sig_col = sig_v.collection;
        const sig = sig_col.data.abort_signal.?;
        if (sig.aborted) {
            const ev_obj = EventObj.create("abort", false, false, false, false, .undef);
            const ev_v = Collection.makeWebEvent(ev_obj);
            defer ev_v.drop();
            ev_obj.target = sig_col.read();
            RtHelpers.scheduleCallback(cb, ev_v);
            return makeDisposable(Callable.make(noopDispose, 0, 0, &.{}));
        }
        sig.addListener(sig_col, "abort", cb, true);
        return makeDisposable(Callable.make(disposeAbortThunk, 0, 0, &.{ sig_v.read(), cb.read() }));
    }

    const OnSignalOpt = union(enum) { none, signal: *Collection, invalid: []const u8 };

    fn parseOnSignal(opts: V) OnSignalOpt {
        if (opts == .undef or opts == .nil) return .none;
        if (opts != .collection or opts.collection.kind != .object)
            return .{ .invalid = "The \"options\" argument must be of type object" };
        const sig_slot = opts.collection.lookup("signal") orelse return .none;
        if (sig_slot.* == .undef or sig_slot.* == .nil) return .none;
        if (sig_slot.* != .collection or sig_slot.collection.kind != .abort_signal)
            return .{ .invalid = "The \"options.signal\" property must be an instance of AbortSignal" };
        return .{ .signal = sig_slot.collection };
    }
    fn makeAbortErr(reason: V) V {
        const err_v = if (reason != .undef)
            Collection.make(false, &.{ str("name"), str("AbortError"), str("message"), str("The operation was aborted"), str("code"), str("ABORT_ERR"), str("cause"), reason })
        else
            Collection.make(false, &.{ str("name"), str("AbortError"), str("message"), str("The operation was aborted"), str("code"), str("ABORT_ERR") });
        err_v.collection.is_error = true;
        return err_v;
    }
    fn selfAsyncIterThunk(frame: Frame) V {
        defer Builtins.release(frame.args);
        return frame.receiver.read();
    }
    fn failOnState(st: *Collection, err: V) void {
        const waiters = st.items[1].collection;
        if (waiters.items.len > 0) {
            const old_waiters = waiters.items;
            const old_cap = waiters.cap;
            waiters.items = &.{};
            waiters.cap = 0;
            for (old_waiters) |w| {
                PromiseBuiltin.rejectPromise(w.collection, err.read());
                w.drop();
            }
            if (old_cap > 0) allocator.free(old_waiters.ptr[0..old_cap]) else allocator.free(old_waiters);
            err.drop();
            return;
        }
        st.items[3].replace(err);
        st.items[4] = boolean(true);
    }
    fn clearOnQueues(st: *Collection) void {
        if (st.items[4].boolean) {
            st.items[4] = boolean(false);
            st.items[3].replace(.undef);
        }
        const queue = st.items[0].collection;
        if (queue.items.len > 0) {
            const old_q = queue.items;
            const old_q_cap = queue.cap;
            queue.items = &.{};
            queue.cap = 0;
            for (old_q) |item| item.drop();
            if (old_q_cap > 0) allocator.free(old_q.ptr[0..old_q_cap]) else allocator.free(old_q);
        }
        const waiters = st.items[1].collection;
        if (waiters.items.len > 0) {
            const old_w = waiters.items;
            const old_w_cap = waiters.cap;
            waiters.items = &.{};
            waiters.cap = 0;
            for (old_w) |w| {
                PromiseBuiltin.resolvePromise(w.collection, GeneratorOps.makeIterResult(.undef, true));
                w.drop();
            }
            if (old_w_cap > 0) allocator.free(old_w.ptr[0..old_w_cap]) else allocator.free(old_w);
        }
    }
    fn onEventThunk(frame: Frame) V {
        const st = frame.env[0].collection;
        if (st.items[2].boolean) {
            Builtins.release(frame.args);
            return .undef;
        }
        const row = Collection.make(true, frame.args);
        const waiters = st.items[1].collection;
        if (waiters.items.len > 0) {
            const p_v = waiters.items[0];
            std.mem.copyForwards(V, waiters.items[0 .. waiters.items.len - 1], waiters.items[1..]);
            waiters.resizeItems(waiters.items.len - 1);
            defer p_v.drop();
            PromiseBuiltin.resolvePromise(p_v.collection, GeneratorOps.makeIterResult(row, false));
            return .undef;
        }
        st.items[0].collection.pushItem(row);
        return .undef;
    }
    fn onErrThunk(frame: Frame) V {
        const st = frame.env[0].collection;
        if (st.items[2].boolean) {
            Builtins.release(frame.args);
            return .undef;
        }
        st.items[2] = boolean(true);
        const err = Builtins.arg(frame.args, 0).read();
        Builtins.release(frame.args);
        failOnState(st, err);
        return .undef;
    }
    fn onAbortThunk(frame: Frame) V {
        defer frame.releaseExtra(1);
        const ev = Builtins.arg(frame.args, 0);
        defer ev.drop();
        const st = frame.env[0].collection;
        if (st.items[2].boolean) return .undef;
        st.items[2] = boolean(true);
        var reason: V = .undef;
        if (ev == .collection and ev.collection.kind == .web_event) {
            const tgt = ev.collection.data.web_event.?.target;
            if (tgt == .collection and tgt.collection.kind == .abort_signal) reason = tgt.collection.data.abort_signal.?.reason.read();
        }
        failOnState(st, makeAbortErr(reason));
        return .undef;
    }
    fn onCleanup(env: []const V) void {
        const emitter = env[1];
        const ev_val = env[2];
        const on_ev = env[3];
        const on_err = env[4];
        const sig_v = env[5];
        const on_abort = env[6];
        if (NodeEvents.unwrapEmitterCol(emitter)) |ec| {
            const key = EventKey.fromV(ev_val);
            defer key.deinit();
            const ee = ec.data.event_emitter.?;
            ee.removeListener(emitter, key, on_ev);
            if (on_err == .callable) ee.removeListener(emitter, EventKey.strRef("error"), on_err);
        } else if (emitter == .collection) {
            const ev_name = ev_val.str.bytes;
            if (emitter.collection.kind == .event_target) {
                emitter.collection.data.event_target.?.removeEntry(ev_name, on_ev);
            } else if (emitter.collection.kind == .abort_signal) {
                emitter.collection.data.abort_signal.?.removeListener(ev_name, on_ev);
            }
        }
        if (sig_v == .collection and sig_v.collection.kind == .abort_signal and on_abort == .callable) {
            sig_v.collection.data.abort_signal.?.removeListener("abort", on_abort);
        }
    }
    fn onNextThunk(frame: Frame) V {
        defer Builtins.release(frame.args);
        const st = frame.env[0].collection;
        const queue = st.items[0].collection;
        if (queue.items.len > 0) {
            const val = queue.items[0];
            std.mem.copyForwards(V, queue.items[0 .. queue.items.len - 1], queue.items[1..]);
            queue.resizeItems(queue.items.len - 1);
            return AsyncIterOps.resolvedResult(val, false);
        }
        if (st.items[4].boolean) {
            st.items[4] = boolean(false);
            const err = st.items[3];
            st.items[3] = .undef;
            onCleanup(frame.env);
            if (pending != null) {
                err.drop();
                return .undef;
            }
            return AsyncIterOps.rejectedPromise(err);
        }
        if (st.items[2].boolean) {
            onCleanup(frame.env);
            if (pending != null) return .undef;
            return AsyncIterOps.resolvedResult(.undef, true);
        }
        const p = Collection.makePromise();
        st.items[1].collection.pushItem(p.read());
        return p;
    }
    fn onReturnThunk(frame: Frame) V {
        defer Builtins.release(frame.args);
        const st = frame.env[0].collection;
        st.items[2] = boolean(true);
        onCleanup(frame.env);
        clearOnQueues(st);
        if (pending != null) return .undef;
        return AsyncIterOps.resolvedResult(Builtins.arg(frame.args, 0).read(), true);
    }
    fn onThrowThunk(frame: Frame) V {
        defer Builtins.release(frame.args);
        const st = frame.env[0].collection;
        st.items[2] = boolean(true);
        onCleanup(frame.env);
        clearOnQueues(st);
        if (pending != null) return .undef;
        return AsyncIterOps.rejectedPromise(Builtins.arg(frame.args, 0).read());
    }
    fn makeOnMethod(func: *const fn (Frame) V, arity: usize, st: V, emitter: V, ev_val: V, on_event: V, on_err: V, sig_v: V, on_abort: V) V {
        return Callable.make(func, arity, 0, &.{ st.read(), emitter.read(), ev_val.read(), on_event.read(), on_err.read(), sig_v.read(), on_abort.read() });
    }
    fn makeOnIterObj(next_fn: V, ret_fn: V, throw_fn: V) V {
        if (comptime feat.symbol) {
            const sym = SymbolRuntime.makeWellKnown(SymbolRuntime.ASYNC_ITERATOR_ID, "Symbol.asyncIterator");
            const self_fn = Callable.make(selfAsyncIterThunk, 0, 0, &.{});
            return Collection.make(false, &.{ str("next"), next_fn, str("return"), ret_fn, str("throw"), throw_fn, sym, self_fn });
        }
        return Collection.make(false, &.{ str("next"), next_fn, str("return"), ret_fn, str("throw"), throw_fn });
    }
    fn onAsync(args: []const V) V {
        if (comptime !feat.async_rt) {
            Builtins.release(args);
            fail("events.on requires async runtime");
        } else {
            if (!use_arc) fail("EventEmitter requires ARC");
            defer Builtins.release(args);
            const tv = Builtins.arg(args, 0);
            const ee_col = NodeEvents.unwrapEmitterCol(tv);
            const is_target = tv == .collection and (tv.collection.kind == .event_target or tv.collection.kind == .abort_signal);
            if (ee_col == null and !is_target)
                return errArg("The \"emitter\" argument must be an instance of EventEmitter or EventTarget");
            var sig_col: ?*Collection = null;
            switch (parseOnSignal(Builtins.arg(args, 2))) {
                .none => {},
                .signal => |sc| {
                    if (sc.data.abort_signal.?.aborted) {
                        pending = makeAbortErr(sc.data.abort_signal.?.reason.read());
                        return .undef;
                    }
                    sig_col = sc;
                },
                .invalid => |msg| return errArg(msg),
            }
            const st = Collection.make(true, &.{ Collection.make(true, &.{}), Collection.make(true, &.{}), boolean(false), .undef, boolean(false) });
            defer st.drop();
            const on_event = Callable.make(onEventThunk, 0, 0, &.{st.read()});
            defer on_event.drop();
            var on_err: V = .undef;
            defer on_err.drop();
            var on_abort: V = .undef;
            defer on_abort.drop();
            var ev_val: V = .undef;
            defer ev_val.drop();
            const target_col = ee_col orelse tv.collection;
            switch (target_col.kind) {
                .event_emitter => {
                    const key = EventKey.fromV(Builtins.arg(args, 1));
                    defer key.deinit();
                    ev_val = key.toV();
                    const ee = target_col.data.event_emitter.?;
                    if (key.isStr("error")) {
                        ee.addListener(tv, target_col, key, on_event, false, false, 0);
                    } else {
                        const pid = NodeEvents.next_pair_id;
                        NodeEvents.next_pair_id += 1;
                        on_err = Callable.make(onErrThunk, 1, 0, &.{st.read()});
                        ee.addListener(tv, target_col, key, on_event, false, false, pid);
                        if (pending == null) ee.addListener(tv, target_col, EventKey.strRef("error"), on_err, true, false, pid);
                    }
                    if (pending != null) {
                        ee.removeListener(tv, key, on_event);
                        return .undef;
                    }
                },
                .event_target, .abort_signal => {
                    const ev_name = RtHelpers.toWebString(Builtins.arg(args, 1));
                    defer allocator.free(ev_name);
                    ev_val = RtHelpers.makeStr(ev_name);
                    if (target_col.kind == .event_target) target_col.data.event_target.?.addEntry(target_col, ev_name, on_event, false) else target_col.data.abort_signal.?.addListener(target_col, ev_name, on_event, false);
                },
                else => unreachable,
            }
            if (sig_col) |sc| {
                on_abort = Callable.make(onAbortThunk, 1, 0, &.{st.read()});
                sc.data.abort_signal.?.addListener(sc, "abort", on_abort, true);
            }
            const sig_v: V = if (sig_col) |sc| .{ .collection = sc } else .undef;
            const next_fn = makeOnMethod(onNextThunk, 0, st, tv, ev_val, on_event, on_err, sig_v, on_abort);
            const ret_fn = makeOnMethod(onReturnThunk, 1, st, tv, ev_val, on_event, on_err, sig_v, on_abort);
            const throw_fn = makeOnMethod(onThrowThunk, 1, st, tv, ev_val, on_event, on_err, sig_v, on_abort);
            return makeOnIterObj(next_fn, ret_fn, throw_fn);
        }
    }

    var emitter_proto: ?*Collection = null;

    fn attachEmitterOn(obj: *Collection) *Collection {
        if (obj.lookup("\x00ee")) |sl| {
            if (sl.* == .collection and sl.collection.kind == .event_emitter) return sl.collection;
        }
        if (!use_arc) fail("EventEmitter requires ARC");
        const ee = EventEmitterObj.create();
        ee.max_listeners = NodeEvents.default_max_listeners;
        const ee_v = Collection.makeEventEmitter(ee);
        CallableProps.appendRaw(obj, str("\x00ee"), ee_v);
        return ee_v.collection;
    }
    fn ensureEmitterCol(v: V) ?*Collection {
        if (v == .collection) {
            if (v.collection.kind == .event_emitter) return v.collection;
            if (v.collection.kind == .object) return attachEmitterOn(v.collection);
            return null;
        }
        if (v == .callable) return attachEmitterOn(CallableProps.ensureProps(v.callable));
        return null;
    }
    fn makeProtoMethod(comptime name: []const u8, arity: u16) V {
        const S = struct {
            fn run(frame: Frame) V {
                defer Builtins.release(frame.args);
                const ee_col = ensureEmitterCol(frame.receiver) orelse
                    return Flow.throwError("TypeError", "EventEmitter method called on incompatible receiver");
                return NodeEvents.emitterSubMethod(name, frame.receiver, .{ .collection = ee_col }, frame.args);
            }
        };
        return .{ .callable = .{ .code = S.run, .arity = arity, .named = 0, .env = null } };
    }
    fn ensureEmitterProto() *Collection {
        if (emitter_proto) |p| return p;
        const col = Collection.make(false, &.{}).collection;
        const on_fn = makeProtoMethod("on", 2);
        const off_fn = makeProtoMethod("off", 2);
        CallableProps.appendRaw(col, str("on"), on_fn);
        CallableProps.appendRaw(col, str("addListener"), on_fn.read());
        CallableProps.appendRaw(col, str("off"), off_fn);
        CallableProps.appendRaw(col, str("removeListener"), off_fn.read());
        inline for (.{
            .{ "once", 2 },               .{ "prependListener", 2 }, .{ "prependOnceListener", 2 },
            .{ "removeAllListeners", 1 }, .{ "emit", 1 },            .{ "listeners", 1 },
            .{ "rawListeners", 1 },       .{ "listenerCount", 1 },   .{ "eventNames", 0 },
            .{ "setMaxListeners", 1 },    .{ "getMaxListeners", 0 },
        }) |spec| {
            CallableProps.appendRaw(col, str(spec[0]), makeProtoMethod(spec[0], spec[1]));
        }
        emitter_proto = col;
        return col;
    }
    fn emitterProto(args: []const V) V {
        defer Builtins.release(args);
        return (V{ .collection = ensureEmitterProto() }).read();
    }
    fn lookupProtoMethod(name: []const u8) V {
        const col = ensureEmitterProto();
        if (col.lookup(name)) |sl| return sl.read();
        return .undef;
    }
    fn cleanup() void {
        if (emitter_proto) |p| {
            emitter_proto = null;
            p.drop();
        }
    }
};
