// Native node:events EventKey and extended EventEmitter utility APIs.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const EventEmitterObj = _zls.EventEmitterObj;
const EventObj = _zls.EventObj;
const Frame = _zls.Frame;
const NodeEvents = _zls.NodeEvents;
const NodeEventsExtraOn = _zls.NodeEventsExtraOn;
const RtHelpers = _zls.RtHelpers;
const SymbolRuntime = _zls.SymbolRuntime;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end

pub const EventKey = struct {
    name: []const u8 = "",
    owned: bool = false,
    sym_id: u64 = 0,
    sym_val: V = .undef,

    fn fromV(v: V) EventKey {
        if (comptime feat.symbol) {
            if (v.isCol() and v.asCol().kind == .symbol)
                return .{ .sym_id = v.asCol().data.symbol.?.id, .sym_val = v.read() };
        }
        if (v.isStr()) return .{ .name = v.asStr().bytes };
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
        if (self.sym_id != 0) {
            return .{ .sym_id = self.sym_id, .sym_val = self.sym_val.read() };
        }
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

pub const NodeEventsExtra = struct {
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
                    snap.append(
                        allocator,
                        e.listeners.items[i].fn_val.read(),
                    ) catch @panic("out of memory");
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
                if (e.hasStr("removeListener")) {
                    removed.append(allocator, it) catch @panic("out of memory");
                } else {
                    EventEmitterObj.freeItem(it);
                }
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
        const is_target = tv.isCol() and (tv.asCol().kind == .event_target or
            tv.asCol().kind == .abort_signal);
        if (ee_col == null and !is_target)
            return errArg("The \"emitter\" argument must be an instance of EventEmitter or EventTarget");
        if (ee_col) |ec| return NodeEvents.listenersList(
            ec.data.event_emitter.?,
            if (args.len > 1) args[1..] else &.{},
        );
        const ev_name = RtHelpers.toWebString(Builtins.arg(args, 1));

        defer allocator.free(ev_name);
        var out: std.ArrayList(V) = .empty;
        defer out.deinit(allocator);
        if (tv.asCol().kind == .event_target) {
            for (tv.asCol().data.event_target.?.entries.items) |item| {
                if (eq(u8, item.ev_type, ev_name)) {
                    out.append(allocator, item.listener.read()) catch @panic("out of memory");
                }
            }
        } else {
            for (tv.asCol().data.abort_signal.?.listeners.items) |item| {
                if (eq(u8, item.ev_type, ev_name)) {
                    out.append(allocator, item.listener.read()) catch @panic("out of memory");
                }
            }
        }

        return Collection.make(true, out.items);
    }

    fn setMaxListeners(args: []const V) V {
        defer Builtins.release(args);
        var n_val: f64 = 10.0;
        if (args.len > 0 and !args[0].isUndef()) {
            if (!args[0].isNum() or std.math.isNan(args[0].asNum()) or args[0].asNum() < 0.0)
                return RtHelpers.throwCodeError(
                    "RangeError",
                    "ERR_OUT_OF_RANGE",
                    "The value of \"n\" is out of range. It must be a non-negative number.",
                );
            n_val = args[0].asNum();
        }
        const max_val: usize = if_blk_1: {
            if (std.math.isInf(n_val)) {
                break :if_blk_1 std.math.maxInt(usize);
            }
            break :if_blk_1 @intFromFloat(@trunc(@min(n_val, 9007199254740991.0)));
        };
        if (args.len <= 1) {
            NodeEvents.default_max_listeners = max_val;
            return .undef;
        }
        for (args[1..]) |target| {
            if (NodeEvents.unwrapEmitterCol(target)) |ec| {
                ec.data.event_emitter.?.max_listeners = max_val;
            } else if (target.isCol() and (target.asCol().kind == .event_target or
                target.asCol().kind == .abort_signal))
            {
                // EventTarget and AbortSignal do not cap listener counts.
            } else {
                return errArg(
                    "The \"eventTarget\" argument must be an instance of EventTarget or EventEmitter",
                );
            }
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
        if (NodeEvents.unwrapEmitterCol(tv)) |ec| {
            return Builtins.size(ec.data.event_emitter.?.max_listeners);
        }
        if (tv.isCol() and (tv.asCol().kind == .event_target or tv.asCol().kind == .abort_signal))
            return Builtins.size(NodeEvents.default_max_listeners);
        return errArg("The \"emitter\" argument must be an instance of EventEmitter or EventTarget");
    }

    fn listenerCountStatic(args: []const V) V {
        defer Builtins.release(args);
        const ee_col = NodeEvents.unwrapEmitterCol(Builtins.arg(args, 0)) orelse
            return errArg("The \"emitter\" argument must be an instance of EventEmitter");
        return NodeEvents.emitterMethod("listenerCount", V.makeCol(ee_col), args[1..]);
    }

    fn errorMonitor(args: []const V) V {
        defer Builtins.release(args);
        if (comptime feat.symbol) {
            return SymbolRuntime.makeWellKnown(91, "events.errorMonitor");
        }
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
        if (sig_v.isCol() and sig_v.asCol().kind == .abort_signal) {
            sig_v.asCol().data.abort_signal.?.removeListener("abort", frame.env[1]);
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
        if (!sig_v.isCol() or sig_v.asCol().kind != .abort_signal)
            return errArg("The \"signal\" argument must be an instance of AbortSignal");
        const cb = Builtins.arg(args, 1);
        if (!cb.isCall()) return errArg("The \"listener\" argument must be of type function");
        const sig_col = sig_v.asCol();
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

    const parseOnSignal = NodeEventsExtraOn.parseOnSignal;
    const makeAbortErr = NodeEventsExtraOn.makeAbortErr;
    const selfAsyncIterThunk = NodeEventsExtraOn.selfAsyncIterThunk;
    const failOnState = NodeEventsExtraOn.failOnState;
    const clearOnQueues = NodeEventsExtraOn.clearOnQueues;
    const onEventThunk = NodeEventsExtraOn.onEventThunk;
    const onErrThunk = NodeEventsExtraOn.onErrThunk;
    const onAbortThunk = NodeEventsExtraOn.onAbortThunk;
    const onCleanup = NodeEventsExtraOn.onCleanup;
    const onNextThunk = NodeEventsExtraOn.onNextThunk;
    const onReturnThunk = NodeEventsExtraOn.onReturnThunk;
    const onThrowThunk = NodeEventsExtraOn.onThrowThunk;
    const makeOnMethod = NodeEventsExtraOn.makeOnMethod;
    const makeOnIterObj = NodeEventsExtraOn.makeOnIterObj;
    const onAsync = NodeEventsExtraOn.onAsync;
    const emitter_proto = NodeEventsExtraOn.emitter_proto;
    const attachEmitterOn = NodeEventsExtraOn.attachEmitterOn;
    const ensureEmitterCol = NodeEventsExtraOn.ensureEmitterCol;
    const makeProtoMethod = NodeEventsExtraOn.makeProtoMethod;
    const ensureEmitterProto = NodeEventsExtraOn.ensureEmitterProto;
    const emitterProto = NodeEventsExtraOn.emitterProto;
    const lookupProtoMethod = NodeEventsExtraOn.lookupProtoMethod;
    const cleanup = NodeEventsExtraOn.cleanup;
};
