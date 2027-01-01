// Web Event, EventTarget, and WebEventsBuiltin implementations.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const NodeEvents = _zls.NodeEvents;
const RtHelpers = _zls.RtHelpers;
const String = _zls.String;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end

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
    fn create(
        ev_type: []const u8,
        bubbles: bool,
        cancelable: bool,
        composed: bool,
        is_custom: bool,
        detail: V,
    ) *EventObj {
        const self = allocator.create(EventObj) catch @panic("out of memory");
        self.* = .{
            .ev_type = allocator.dupe(u8, ev_type) catch @panic("out of memory"),
            .bubbles = bubbles,
            .cancelable = cancelable,
            .composed = composed,
            .is_custom = is_custom,
            .detail = detail,
        };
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
        const copy = create(
            self.ev_type,
            self.bubbles,
            self.cancelable,
            self.composed,
            self.is_custom,
            self.detail.read(),
        );
        copy.default_prevented = self.default_prevented;
        copy.stop_prop = self.stop_prop;
        copy.stop_imm = self.stop_imm;
        copy.target = if (self.target_borrowed) .nil else self.target.read();
        if (self.current_borrowed) {
            copy.current_target = .nil;
        } else {
            copy.current_target = self.current_target.read();
        }
        return copy;
    }

    fn reaches(self: *const EventObj, target: *Collection) bool {
        if (self.detail.storage()) |node| {
            if (node.reaches(target)) {
                return true;
            }
        }
        if (!self.target_borrowed) {
            if (self.target.storage()) |node| {
                if (node.reaches(target)) {
                    return true;
                }
            }
        }
        if (!self.current_borrowed) {
            if (self.current_target.storage()) |node| {
                if (node.reaches(target)) {
                    return true;
                }
            }
        }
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
        for (self.entries.items) |item| {
            if (item.listener.storage()) |node| {
                if (node.reaches(target)) return true;
            }
        }
        return false;
    }

    fn addEntry(
        self: *EventTargetObj,
        owner: *Collection,
        ev_type: []const u8,
        listener: V,
        once_flag: bool,
    ) void {
        for (self.entries.items) |item| if (std.mem.eql(u8, item.ev_type, ev_type) and
            V.same(item.listener, listener)) return;
        if (comptime @hasDecl(feat, "strict_acyclic") and feat.strict_acyclic) {
            if (listener.storage()) |node| {
                Collection.epoch += 1;
                if (node.reaches(owner)) fail("cyclic reference");
            }
        }
        self.entries.append(
            allocator,
            .{
                .ev_type = allocator.dupe(u8, ev_type) catch @panic("out of memory"),
                .listener = listener.read(),
                .once = once_flag,
            },
        ) catch @panic("out of memory");
    }

    fn dropAt(self: *EventTargetObj, idx: usize) void {
        const removed = self.entries.orderedRemove(idx);
        allocator.free(removed.ev_type);
        removed.listener.drop();
    }

    fn removeEntry(self: *EventTargetObj, ev_type: []const u8, listener: V) void {
        for (self.entries.items, 0..) |item, i| {
            if (std.mem.eql(u8, item.ev_type, ev_type) and V.same(item.listener, listener)) {
                return self.dropAt(i);
            }
        }
    }
};

pub const WebEventsBuiltin = struct {
    const eq = std.mem.eql;

    fn eventNew(args: []const V, is_custom: bool) V {
        defer Builtins.release(args);
        if (args.len < 1) return Flow.throwError(
            "TypeError",
            if (is_custom)
                "CustomEvent constructor requires at least 1 argument"
            else
                "Event constructor requires at least 1 argument",
        );
        const ev_type = RtHelpers.toWebString(args[0]);
        defer allocator.free(ev_type);
        var bubbles = false;
        var cancelable = false;
        var composed = false;
        var detail: V = if (is_custom) .nil else .undef;
        const init_v = Builtins.arg(args, 1);
        if (!init_v.isUndef() and !init_v.isNil()) {
            if (!init_v.isCol() or init_v.asCol().kind != .object) {
                return Flow.throwError("TypeError", "EventInit must be an object");
            }
            const obj = init_v.asCol();
            if (obj.lookup("bubbles")) |s| bubbles = s.truthy();
            if (obj.lookup("cancelable")) |s| cancelable = s.truthy();
            if (obj.lookup("composed")) |s| composed = s.truthy();
            if (is_custom) {
                if (obj.lookup("detail")) |s| {
                    if (!s.*.isUndef()) {
                        detail = s.read();
                    }
                }
            }
        }
        return Collection.makeWebEvent(EventObj.create(
            ev_type,
            bubbles,
            cancelable,
            composed,
            is_custom,
            detail,
        ));
    }

    fn eventGetProperty(ev: *const EventObj, name: []const u8) V {
        if (eq(u8, name, "type")) {
            return String.adopt(allocator.dupe(u8, ev.ev_type) catch @panic("out of memory"));
        }
        inline for (.{
            .{ "bubbles", "bubbles" },
            .{ "cancelable", "cancelable" },
            .{ "composed", "composed" },
            .{ "defaultPrevented", "default_prevented" },
            .{ "cancelBubble", "stop_prop" },
        }) |sp| if (eq(u8, name, sp[0])) return boolean(@field(ev, sp[1]));
        if (eq(u8, name, "detail")) {
            if (ev.is_custom) {
                return ev.detail.read();
            }
            return .undef;
        }
        if (eq(u8, name, "target")) return ev.target.read();
        if (eq(u8, name, "currentTarget")) return ev.current_target.read();
        if (eq(u8, name, "preventDefault") or eq(u8, name, "stopPropagation") or
            eq(u8, name, "stopImmediatePropagation"))
        {
            fail("Event methods require direct calls");
        }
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
        if (eq(u8, name, "addEventListener") or eq(u8, name, "removeEventListener") or
            eq(u8, name, "dispatchEvent"))
        {
            fail("EventTarget methods require direct calls");
        }
        return .undef;
    }

    fn parseOnceOption(opt: V) bool {
        if (opt.isCol() and opt.asCol().kind == .object) {
            if (opt.asCol().lookup("once")) |slot| {
                return slot.truthy();
            }
        }
        return false;
    }

    fn isOptionSignalAborted(opt: V) bool {
        if (opt.isCol() and opt.asCol().kind == .object) {
            if (opt.asCol().lookup("signal")) |s| {
                if (s.*.isCol() and s.asCol().kind == .abort_signal) {
                    return s.asCol().data.abort_signal.?.aborted;
                }
            }
        }
        return false;
    }

    fn dispatchOnTarget(base: V, t: *EventTargetObj, args: []const V) V {
        if (args.len < 1 or !args[0].isCol() or args[0].asCol().kind != .web_event) {
            return Flow.throwError("TypeError", "EventTarget.dispatchEvent requires an Event argument");
        }
        const ev_col = args[0].asCol();
        const ev = ev_col.data.web_event.?;
        if (ev.dispatching) {
            return Flow.throwError("InvalidStateError", "The event is already being dispatched.");
        }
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
            if (pending == null and !ev.stop_imm) {
                NodeEvents.callBorrowed(cb.asCall(), &.{args[0]}).drop();
            }
            cb.drop();
        }
        return boolean(!ev.default_prevented);
    }

    fn targetMethod(comptime name: []const u8, base: V, args: []const V) V {
        const t = base.asCol().data.event_target.?;
        if (comptime eq(u8, name, "addEventListener")) {
            if (args.len < 2) {
                return Flow.throwError(
                    "TypeError",
                    "EventTarget.addEventListener requires at least 2 arguments",
                );
            }
            if (args[1].isNil() or args[1].isUndef()) return .undef;
            if (!args[1].isCall()) {
                return Flow.throwError("TypeError", "EventTarget listener must be a function");
            }
            const opt = Builtins.arg(args, 2);
            if (isOptionSignalAborted(opt)) return .undef;
            const ev_type = RtHelpers.toWebString(args[0]);
            defer allocator.free(ev_type);
            t.addEntry(base.asCol(), ev_type, args[1], parseOnceOption(opt));
            return .undef;
        }

        if (comptime eq(u8, name, "removeEventListener")) {
            if (args.len < 2) {
                return Flow.throwError(
                    "TypeError",
                    "EventTarget.removeEventListener requires at least 2 arguments",
                );
            }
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
