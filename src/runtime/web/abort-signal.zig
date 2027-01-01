// Native WHATWG AbortController and AbortSignal runtime (abort, timeout, any, throwIfAborted).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const EventLoop = _zls.EventLoop;
const EventObj = _zls.EventObj;
const EventTargetObj = _zls.EventTargetObj;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const Iterator = _zls.Iterator;
const NodeEvents = _zls.NodeEvents;
const NumberBuiltin = _zls.NumberBuiltin;
const RtHelpers = _zls.RtHelpers;
const V = _zls.V;
const WebEventsBuiltin = _zls.WebEventsBuiltin;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const AbortSignalObj = struct {
    aborted: bool = false,
    reason: V = .undef,
    listeners: std.ArrayList(EventTargetObj.Entry) = .empty,
    dependents: std.ArrayList(*Collection) = .empty,

    fn create() *AbortSignalObj {
        const self = allocator.create(AbortSignalObj) catch @panic("out of memory");
        self.* = .{};
        return self;
    }

    fn deinit(self: *AbortSignalObj) void {
        self.reason.drop();
        for (self.listeners.items) |item| {
            allocator.free(item.ev_type);
            item.listener.drop();
        }

        self.listeners.deinit(allocator);
        for (self.dependents.items) |dep| dep.drop();
        self.dependents.deinit(allocator);
        allocator.destroy(self);
    }

    fn clone(self: *const AbortSignalObj) *AbortSignalObj {
        const copy = create();
        copy.aborted = self.aborted;
        copy.reason = self.reason.read();
        return copy;
    }

    fn reaches(self: *const AbortSignalObj, target: *Collection) bool {
        if (self.reason.storage()) |node| {
            if (node.reaches(target)) return true;
        }

        for (self.listeners.items) |item| {
            if (item.listener.storage()) |node| {
                if (node.reaches(target)) return true;
            }
        }

        for (self.dependents.items) |dep| {
            if (dep.reaches(target)) return true;
        }

        return false;
    }

    fn addListener(
        self: *AbortSignalObj,
        owner: *Collection,
        ev_type: []const u8,
        listener: V,
        once_flag: bool,
    ) void {
        if (self.aborted or !std.mem.eql(u8, ev_type, "abort")) return;
        for (self.listeners.items) |item| {
            if (std.mem.eql(u8, item.ev_type, ev_type) and V.same(item.listener, listener)) {
                return;
            }
        }

        if (comptime @hasDecl(feat, "strict_acyclic") and feat.strict_acyclic) {
            if (listener.storage()) |node| {
                Collection.epoch += 1;
                if (node.reaches(owner)) fail("cyclic reference");
            }
        }

        self.listeners.append(allocator, .{
            .ev_type = allocator.dupe(u8, ev_type) catch @panic("out of memory"),
            .listener = listener.read(),
            .once = once_flag,
        }) catch @panic("out of memory");
    }

    fn removeListener(self: *AbortSignalObj, ev_type: []const u8, listener: V) void {
        for (self.listeners.items, 0..) |item, i| {
            if (std.mem.eql(u8, item.ev_type, ev_type) and V.same(item.listener, listener)) {
                const removed = self.listeners.orderedRemove(i);
                allocator.free(removed.ev_type);
                removed.listener.drop();
                return;
            }
        }
    }

    fn dispatchAbortEvent(sig_col: *Collection, listeners: []const EventTargetObj.Entry) void {
        if (listeners.len == 0) return;
        const ev_obj = EventObj.create("abort", false, false, false, false, .undef);
        const ev_v = Collection.makeWebEvent(ev_obj);
        defer ev_v.drop();
        ev_obj.beginDispatch(V.makeCol(sig_col));
        defer ev_obj.endDispatch(ev_v.asCol(), sig_col);
        for (listeners) |item| {
            if (pending != null or ev_obj.stop_imm) break;
            NodeEvents.callBorrowed(item.listener.asCall(), &.{ev_v}).drop();
        }
    }

    fn collectAndMark(
        self: *AbortSignalObj,
        sig_col: *Collection,
        reason_val: V,
        order: *std.ArrayList(*Collection),
    ) void {
        if (self.aborted) {
            reason_val.drop();
            return;
        }

        if (comptime @hasDecl(feat, "strict_acyclic") and feat.strict_acyclic) {
            if (reason_val.storage()) |node| {
                Collection.epoch += 1;
                if (node.reaches(sig_col)) {
                    reason_val.drop();
                    fail("cyclic reference");
                }
            }
        }

        self.aborted = true;
        self.reason = reason_val;
        order.append(allocator, sig_col.read().asCol()) catch @panic("out of memory");
        var snap_deps = self.dependents;
        self.dependents = .empty;
        defer {
            for (snap_deps.items) |dep| dep.drop();
            snap_deps.deinit(allocator);
        }

        for (snap_deps.items) |dep| dep.data.abort_signal.?.collectAndMark(dep, self.reason.read(), order);
    }

    fn triggerAbort(self: *AbortSignalObj, sig_col: *Collection, reason_opt: ?V) void {
        if (self.aborted) {
            if (reason_opt) |r| r.drop();
            return;
        }

        const reason_val = if (reason_opt) |r|
            r
        else
            RtHelpers.makeDomError("AbortError", "This operation was aborted", 20);
        var order: std.ArrayList(*Collection) = .empty;
        defer {
            for (order.items) |col| col.drop();
            order.deinit(allocator);
        }

        self.collectAndMark(sig_col, reason_val, &order);
        for (order.items) |col| {
            const sig = col.data.abort_signal.?;
            var snap_listeners = sig.listeners;
            sig.listeners = .empty;
            defer {
                for (snap_listeners.items) |item| {
                    allocator.free(item.ev_type);
                    item.listener.drop();
                }

                snap_listeners.deinit(allocator);
            }

            if (pending == null) dispatchAbortEvent(col, snap_listeners.items);
        }
    }
};

pub const AbortControllerObj = struct {
    signal_col: *Collection,

    fn create() *AbortControllerObj {
        const sig_v = Collection.makeAbortSignal(AbortSignalObj.create());
        const self = allocator.create(AbortControllerObj) catch @panic("out of memory");
        self.* = .{ .signal_col = sig_v.asCol() };
        return self;
    }

    fn deinit(self: *AbortControllerObj) void {
        self.signal_col.drop();
        allocator.destroy(self);
    }

    fn reaches(self: *const AbortControllerObj, target: *Collection) bool {
        return self.signal_col.reaches(target);
    }
};

pub const AbortBuiltin = struct {
    const eq = std.mem.eql;
    const makeDomError = RtHelpers.makeDomError;

    fn controllerNew(args: []const V) V {
        if (!use_arc) fail("AbortController requires ARC");
        defer Builtins.release(args);
        return Collection.makeAbortController(AbortControllerObj.create());
    }

    fn controllerGetProperty(c: *const AbortControllerObj, name: []const u8) V {
        if (eq(u8, name, "signal")) return c.signal_col.read();
        if (eq(u8, name, "abort")) fail("AbortController methods require direct calls");
        return .undef;
    }

    fn controllerMethod(comptime name: []const u8, base: V, args: []const V) V {
        if (comptime eq(u8, name, "abort")) {
            const c = base.asCol().data.abort_controller.?;
            const reason_opt: ?V = if (args.len > 0 and !args[0].isUndef())
                args[0].read()
            else
                null;
            c.signal_col.data.abort_signal.?.triggerAbort(c.signal_col, reason_opt);
            return .undef;
        }

        fail("unsupported AbortController method");
    }

    fn signalAbortStatic(args: []const V) V {
        defer Builtins.release(args);
        const sig = AbortSignalObj.create();
        sig.aborted = true;
        sig.reason = if (args.len > 0 and !args[0].isUndef())
            args[0].read()
        else
            makeDomError("AbortError", "This operation was aborted", 20);
        return Collection.makeAbortSignal(sig);
    }

    fn timeoutCallback(frame: Frame) V {
        defer frame.releaseExtra(0);
        const sig_col = frame.env[0].asCol();
        const err_v = makeDomError("TimeoutError", "The operation was aborted due to timeout", 23);
        sig_col.data.abort_signal.?.triggerAbort(sig_col, err_v);
        return .undef;
    }

    fn signalTimeoutStatic(args: []const V) V {
        if (!use_arc) fail("AbortSignal.timeout requires ARC");
        defer Builtins.release(args);
        if (args.len < 1) {
            return Flow.throwError("TypeError", "AbortSignal.timeout requires 1 argument");
        }

        if (args[0].isCol() or args[0].isCall()) {
            return Flow.throwError("TypeError", "AbortSignal.timeout delay must be a number");
        }

        const ms = NumberBuiltin.toNumber(args[0]);
        if (!std.math.isFinite(ms) or ms < 0) {
            return Flow.throwError(
                "RangeError",
                "AbortSignal.timeout delay must be a non-negative finite number",
            );
        }

        const sig_v = Collection.makeAbortSignal(AbortSignalObj.create());
        const cb = Callable.make(timeoutCallback, 0, 0, &.{sig_v.read()});
        EventLoop.scheduleTimer(&.{ cb, num(ms) }, false).drop();
        return sig_v;
    }

    fn signalAnyStatic(args: []const V) V {
        if (!use_arc) fail("AbortSignal.any requires ARC");
        defer Builtins.release(args);
        if (args.len < 1 or !Iterator.canIterate(args[0])) {
            return Flow.throwError(
                "TypeError",
                "AbortSignal.any requires an iterable of AbortSignal objects",
            );
        }

        var sources: std.ArrayList(*Collection) = .empty;
        defer {
            for (sources.items) |src| src.drop();
            sources.deinit(allocator);
        }

        var iter = Iterator.initBorrowed(args[0]);
        defer iter.deinit();
        while (iter.next()) |item| {
            if (!item.isCol() or item.asCol().kind != .abort_signal) {
                item.drop();
                return Flow.throwError("TypeError", "AbortSignal.any elements must be AbortSignal instances");
            }

            sources.append(allocator, item.asCol()) catch @panic("out of memory");
        }

        for (sources.items) |src_col| {
            const src_sig = src_col.data.abort_signal.?;
            if (src_sig.aborted) {
                const pre = AbortSignalObj.create();
                pre.aborted = true;
                pre.reason = src_sig.reason.read();
                return Collection.makeAbortSignal(pre);
            }
        }

        const composite_v = Collection.makeAbortSignal(AbortSignalObj.create());
        const composite_col = composite_v.asCol();
        for (sources.items) |src_col| {
            const src_sig = src_col.data.abort_signal.?;
            if (std.mem.indexOfScalar(*Collection, src_sig.dependents.items, composite_col) == null) {
                src_sig.dependents.append(
                    allocator,
                    composite_col.read().asCol(),
                ) catch @panic("out of memory");
            }
        }

        return composite_v;
    }

    fn signalGetProperty(s: *const AbortSignalObj, name: []const u8) V {
        if (eq(u8, name, "aborted")) return boolean(s.aborted);
        if (eq(u8, name, "reason")) return s.reason.read();
        if (eq(u8, name, "throwIfAborted") or eq(u8, name, "addEventListener") or eq(
            u8,
            name,
            "removeEventListener",
        )) {
            fail("AbortSignal methods require direct calls");
        }

        return .undef;
    }

    fn signalMethod(comptime name: []const u8, base: V, args: []const V) V {
        const s = base.asCol().data.abort_signal.?;
        if (comptime eq(u8, name, "throwIfAborted")) {
            if (s.aborted) pending = s.reason.read();
            return .undef;
        }

        if (comptime eq(u8, name, "addEventListener")) {
            if (!use_arc) fail("AbortSignal.addEventListener requires ARC");
            if (args.len < 2) {
                return Flow.throwError(
                    "TypeError",
                    "AbortSignal.addEventListener requires at least 2 arguments",
                );
            }

            if (args[1].isNil() or args[1].isUndef()) return .undef;
            if (!args[1].isCall()) {
                return Flow.throwError("TypeError", "AbortSignal listener must be a function");
            }

            const opt = Builtins.arg(args, 2);
            if (WebEventsBuiltin.isOptionSignalAborted(opt)) return .undef;
            const ev_type = RtHelpers.toWebString(args[0]);
            defer allocator.free(ev_type);
            s.addListener(base.asCol(), ev_type, args[1], WebEventsBuiltin.parseOnceOption(opt));
            return .undef;
        }

        if (comptime eq(u8, name, "removeEventListener")) {
            if (args.len < 2) {
                return Flow.throwError(
                    "TypeError",
                    "AbortSignal.removeEventListener requires at least 2 arguments",
                );
            }

            if (!args[1].isCall()) return .undef;
            const ev_type = RtHelpers.toWebString(args[0]);
            defer allocator.free(ev_type);
            s.removeListener(ev_type, args[1]);
            return .undef;
        }

        fail("unsupported AbortSignal method");
    }
};
