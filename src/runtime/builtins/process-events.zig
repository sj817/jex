// Native Node.js process EventEmitter registry (on/once/off/emit/beforeExit/exit).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const NodeCpIpc = _zls.NodeCpIpc;
const NodeEvents = _zls.NodeEvents;
const NodeEventsExtra = _zls.NodeEventsExtra;
const RtHelpers = _zls.RtHelpers;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const ProcessEvents = struct {
    const eq = std.mem.eql;
    const Listener = struct { event: []u8, cb: V, once: bool };

    var list: std.ArrayList(Listener) = .empty;
    var exit_emitted: bool = false;

    fn freeItem(item: Listener) void {
        allocator.free(item.event);
        item.cb.drop();
    }

    fn cleanup() void {
        var saved = list;
        list = .empty;
        exit_emitted = false;
        for (saved.items) |item| freeItem(item);
        saved.deinit(allocator);
        NodeEventsExtra.cleanup();
    }

    fn on(args: []const V, once: bool, prepend: bool) V {
        if (!use_arc) fail("process events require ARC");
        defer Builtins.release(args);

        if (args.len < 2 or !args[0].isStr()) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"event\" argument must be of type string",
            );
        }

        if (!args[1].isCall()) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"listener\" argument must be of type function",
            );
        }

        const ev_name = args[0].asStr().bytes;
        const item = Listener{
            .event = allocator.dupe(u8, ev_name) catch @panic("out of memory"),
            .cb = args[1].read(),
            .once = once,
        };
        if (prepend) {
            list.insert(allocator, 0, item) catch @panic("out of memory");
        } else {
            list.append(allocator, item) catch @panic("out of memory");
        }

        if (comptime feat.cp_ipc) {
            if (eq(u8, ev_name, "message") or eq(u8, ev_name, "disconnect")) {
                NodeCpIpc.ensureChildIpc();
            }
        }

        return .undef;
    }

    fn off(args: []const V) V {
        defer Builtins.release(args);

        if (args.len < 2 or !args[0].isStr()) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"event\" argument must be of type string",
            );
        }

        if (!args[1].isCall()) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"listener\" argument must be of type function",
            );
        }

        const ev_name = args[0].asStr().bytes;
        var i = list.items.len;
        while (i > 0) {
            i -= 1;
            const item = list.items[i];
            if (eq(u8, item.event, ev_name) and V.same(item.cb, args[1])) {
                freeItem(list.orderedRemove(i));
                return .undef;
            }
        }

        return .undef;
    }

    fn removeAllListeners(args: []const V) V {
        defer Builtins.release(args);

        if (args.len == 0 or args[0].isUndef()) {
            var saved = list;
            list = .empty;
            for (saved.items) |item| freeItem(item);
            saved.deinit(allocator);
            return .undef;
        }

        if (!args[0].isStr()) return .undef;
        const target = args[0].asStr().bytes;
        var i: usize = 0;
        while (i < list.items.len) {
            if (eq(u8, list.items[i].event, target)) {
                freeItem(list.orderedRemove(i));
            } else {
                i += 1;
            }
        }

        return .undef;
    }

    fn emitSlice(ev_name: []const u8, ev_args: []const V) bool {
        var snap: std.ArrayList(V) = .empty;
        defer snap.deinit(allocator);

        var i: usize = 0;
        while (i < list.items.len) {
            const item = list.items[i];
            if (eq(u8, item.event, ev_name)) {
                snap.append(allocator, item.cb.read()) catch @panic("out of memory");
                if (item.once) {
                    freeItem(list.orderedRemove(i));
                } else {
                    i += 1;
                }
            } else {
                i += 1;
            }
        }

        if (snap.items.len == 0) return false;
        var ran = false;
        for (snap.items) |cb| {
            if (pending == null) {
                ran = true;
                NodeEvents.callBorrowed(cb.asCall(), ev_args).drop();
            }

            cb.drop();
        }

        return ran;
    }

    fn emit(args: []const V) V {
        defer Builtins.release(args);

        if (args.len < 1 or !args[0].isStr()) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"event\" argument must be of type string",
            );
        }

        const had = emitSlice(args[0].asStr().bytes, args[1..]);
        return boolean(had);
    }

    fn listenerCount(args: []const V) V {
        defer Builtins.release(args);

        if (args.len < 1 or !args[0].isStr()) return num(0);
        const target = args[0].asStr().bytes;
        const filter_cb: ?V =
            if (args.len > 1 and args[1].isCall())
                args[1]
            else
                null;
        var count: usize = 0;
        for (list.items) |item| {
            if (eq(u8, item.event, target) and (filter_cb == null or V.same(item.cb, filter_cb.?))) {
                count += 1;
            }
        }

        return Builtins.size(count);
    }

    fn listeners(args: []const V) V {
        defer Builtins.release(args);

        if (args.len < 1 or !args[0].isStr()) return Collection.make(true, &.{});
        const target = args[0].asStr().bytes;
        var out: std.ArrayList(V) = .empty;
        defer out.deinit(allocator);

        for (list.items) |item| {
            if (eq(u8, item.event, target)) {
                out.append(allocator, item.cb.read()) catch @panic("out of memory");
            }
        }

        return Collection.make(true, out.items);
    }

    fn eventNames(args: []const V) V {
        defer Builtins.release(args);

        var out: std.ArrayList(V) = .empty;
        defer out.deinit(allocator);

        for (list.items) |item| {
            var seen = false;
            for (out.items) |existing| {
                if (eq(u8, existing.asStr().bytes, item.event)) {
                    seen = true;
                    break;
                }
            }

            if (!seen) {
                out.append(allocator, RtHelpers.makeStr(item.event)) catch @panic("out of memory");
            }
        }

        return Collection.make(true, out.items);
    }

    fn emitBeforeExit(code: u8) bool {
        return emitSlice("beforeExit", &.{num(@floatFromInt(code))});
    }

    fn emitExit(code: u8) void {
        if (exit_emitted) return;
        exit_emitted = true;
        _ = emitSlice("exit", &.{num(@floatFromInt(code))});
    }

    fn call(comptime name: []const u8, args: []const V) ?V {
        if (comptime eq(u8, name, "process_on") or eq(u8, name, "process_addListener")) {
            return on(args, false, false);
        }

        if (comptime eq(u8, name, "process_once")) return on(args, true, false);
        if (comptime eq(u8, name, "process_prependListener")) return on(args, false, true);
        if (comptime eq(u8, name, "process_prependOnceListener")) return on(args, true, true);
        if (comptime eq(u8, name, "process_off") or eq(u8, name, "process_removeListener")) {
            return off(args);
        }

        if (comptime eq(u8, name, "process_removeAllListeners")) {
            return removeAllListeners(args);
        }

        if (comptime eq(u8, name, "process_emit")) return emit(args);
        if (comptime eq(u8, name, "process_listenerCount")) return listenerCount(args);
        if (comptime eq(u8, name, "process_listeners")) return listeners(args);
        if (comptime eq(u8, name, "process_eventNames")) return eventNames(args);
        return null;
    }
};
