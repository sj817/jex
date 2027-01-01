// Native Stage 11 node:net autoSelectFamily defaults and node:worker_threads extras.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const entry = _zls.entry;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const MessageChannelRuntime = _zls.MessageChannelRuntime;
const RtHelpers = _zls.RtHelpers;
const SymbolRuntime = _zls.SymbolRuntime;
const V = _zls.V;
const WorkerBuiltin = _zls.WorkerBuiltin;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end
pub const NodeNetWt39 = struct {
    const EnvEntry = struct { key: V, val: V };

    var default_auto_select_family: bool = true;
    var default_auto_select_family_timeout: f64 = 250.0;
    var env_entries: std.ArrayList(EnvEntry) = .empty;
    var uncloneable_ids: std.ArrayList(u64) = .empty;
    var untransferable_ids: std.ArrayList(u64) = .empty;

    fn getDefaultAutoSelectFamily(args: []const V) V {
        defer Builtins.release(args);
        return boolean(default_auto_select_family);
    }

    fn setDefaultAutoSelectFamily(args: []const V) V {
        defer Builtins.release(args);
        const val = Builtins.arg(args, 0);
        if (!val.isBool()) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"value\" argument must be of type boolean",
            );
        }
        default_auto_select_family = val.asBool();
        return .undef;
    }

    fn getDefaultAutoSelectFamilyAttemptTimeout(args: []const V) V {
        defer Builtins.release(args);
        return num(default_auto_select_family_timeout);
    }

    fn setDefaultAutoSelectFamilyAttemptTimeout(args: []const V) V {
        defer Builtins.release(args);
        const val = Builtins.arg(args, 0);
        if (!val.isNum()) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"value\" argument must be of type number",
            );
        }
        const x = val.asNum();
        if (!std.math.isFinite(x) or @trunc(x) != x or x < 1.0 or x > 2147483647.0) {
            return RtHelpers.throwCodeError(
                "RangeError",
                "ERR_OUT_OF_RANGE",
                "The value of \"value\" is out of range. It must be an integer >= 1 and <= 2147483647",
            );
        }
        default_auto_select_family_timeout = if (x < 10.0) 10.0 else x;
        return .undef;
    }

    fn findEnvEntry(key: V) ?usize {
        for (env_entries.items, 0..) |ent, i| {
            if (ent.key.sameValueZero(key)) return i;
        }
        return null;
    }

    fn setEnvironmentData(args: []const V) V {
        if (!use_arc) fail("worker_threads.setEnvironmentData requires ARC");
        defer Builtins.release(args);
        const key = Builtins.arg(args, 0);
        const val = Builtins.arg(args, 1);
        if (val.isUndef()) {
            if (findEnvEntry(key)) |idx| {
                const rem = env_entries.orderedRemove(idx);
                rem.key.drop();
                rem.val.drop();
            }
            return .undef;
        }
        if (findEnvEntry(key)) |idx| {
            env_entries.items[idx].val.replace(val.read());
            return .undef;
        }
        const norm_key = if (key.isNum() and key.asNum() == 0.0) num(0.0) else key;
        env_entries.append(allocator, .{
            .key = norm_key.read(),
            .val = val.read(),
        }) catch @panic("out of memory");
        return .undef;
    }

    fn getEnvironmentData(args: []const V) V {
        defer Builtins.release(args);
        if (comptime feat.mc and @hasDecl(WorkerBuiltin, "initWorkerSide")) {
            WorkerBuiltin.initWorkerSide();
        }
        const key = Builtins.arg(args, 0);
        if (findEnvEntry(key)) |idx| return env_entries.items[idx].val.read();
        return .undef;
    }

    fn isMarkableObj(v: V) bool {
        if (!v.isCol()) return false;
        const k = v.asCol().kind;
        return k != .bigint and k != .symbol;
    }

    fn hasId(list: *const std.ArrayList(u64), id: u64) bool {
        return std.mem.indexOfScalar(u64, list.items, id) != null;
    }

    fn addId(list: *std.ArrayList(u64), id: u64) void {
        if (!hasId(list, id)) list.append(allocator, id) catch @panic("out of memory");
    }

    fn markAsUncloneable(args: []const V) V {
        defer Builtins.release(args);
        const obj = Builtins.arg(args, 0);
        if (isMarkableObj(obj)) addId(&uncloneable_ids, obj.asCol().id);
        return .undef;
    }

    fn markAsUntransferable(args: []const V) V {
        defer Builtins.release(args);
        const obj = Builtins.arg(args, 0);
        if (isMarkableObj(obj)) addId(&untransferable_ids, obj.asCol().id);
        return .undef;
    }

    fn isMarkedAsUntransferableVal(val: V) bool {
        return isMarkableObj(val) and hasId(&untransferable_ids, val.asCol().id);
    }

    fn isMarkedAsUntransferable(args: []const V) V {
        defer Builtins.release(args);
        return boolean(isMarkedAsUntransferableVal(Builtins.arg(args, 0)));
    }

    fn isMarkedAsUncloneable(val: V) bool {
        return isMarkableObj(val) and hasId(&uncloneable_ids, val.asCol().id);
    }

    fn receiveMessageOnPort(args: []const V) V {
        if (comptime !feat.mc) {
            Builtins.release(args);
            fail("worker_threads.receiveMessageOnPort requires MessageChannel runtime");
        } else {
            defer Builtins.release(args);
            const port_v = Builtins.arg(args, 0);
            if (!port_v.isCol() or port_v.asCol().kind != .message_port) {
                return RtHelpers.throwCodeError(
                    "TypeError",
                    "ERR_INVALID_ARG_TYPE",
                    "The \"port\" argument must be an instance of MessagePort",
                );
            }
            const mp = port_v.asCol().data.message_port.?;
            if (mp.queue.items.len == 0 and mp.ipc_bridge != null) {
                if (comptime @hasDecl(WorkerBuiltin, "poll")) _ = WorkerBuiltin.poll();
            }
            if (mp.queue.items.len == 0) return .undef;
            const qmsg = mp.queue.orderedRemove(0);
            qmsg.ports.drop();
            if (mp.queue.items.len == 0) MessageChannelRuntime.unmarkPending(port_v.asCol());
            return Collection.make(false, &.{ str("message"), qmsg.data });
        }
    }

    fn isMainThread(args: []const V) V {
        defer Builtins.release(args);
        if (comptime feat.mc and @hasDecl(WorkerBuiltin, "isMainThread")) {
            return boolean(WorkerBuiltin.isMainThread());
        }
        return boolean(true);
    }

    fn threadId(args: []const V) V {
        defer Builtins.release(args);
        if (comptime feat.mc and @hasDecl(WorkerBuiltin, "threadId")) {
            return num(@floatFromInt(WorkerBuiltin.threadId()));
        }
        return num(0);
    }

    fn workerData(args: []const V) V {
        defer Builtins.release(args);
        if (comptime feat.mc and @hasDecl(WorkerBuiltin, "initWorkerSide")) {
            WorkerBuiltin.initWorkerSide();
            if (WorkerBuiltin.wl.is_main) {
                return .nil;
            }
            return WorkerBuiltin.wl.worker_data.read();
        }
        return .nil;
    }

    fn parentPort(args: []const V) V {
        defer Builtins.release(args);
        if (comptime feat.mc and @hasDecl(WorkerBuiltin, "initWorkerSide")) {
            WorkerBuiltin.initWorkerSide();
            if (WorkerBuiltin.wl.parent_port) |c| {
                return c.read();
            } else {
                return .nil;
            }
        }
        return .nil;
    }

    fn resourceLimits(args: []const V) V {
        defer Builtins.release(args);
        if (comptime feat.mc and @hasDecl(WorkerBuiltin, "initWorkerSide")) {
            WorkerBuiltin.initWorkerSide();
            if (!WorkerBuiltin.wl.limits.isUndef()) {
                return WorkerBuiltin.wl.limits.read();
            }
            return Collection.make(false, &.{});
        }
        return Collection.make(false, &.{});
    }

    fn shareEnvSymbol(args: []const V) V {
        defer Builtins.release(args);
        if (comptime feat.symbol) {
            return SymbolRuntime.makeWellKnown(93, "nodejs.worker_threads.SHARE_ENV");
        }
        return str("nodejs.worker_threads.SHARE_ENV");
    }

    fn workerEntryName(args: []const V) V {
        defer Builtins.release(args);
        if (comptime feat.mc and @hasDecl(WorkerBuiltin, "initWorkerSide")) {
            WorkerBuiltin.initWorkerSide();
            if (WorkerBuiltin.wl.is_main) {
                return .undef;
            }
            return RtHelpers.makeStr(WorkerBuiltin.wl.entry);
        }
        return .undef;
    }

    fn cleanup() void {
        var saved = env_entries;
        env_entries = .empty;
        for (saved.items) |ent| {
            ent.key.drop();
            ent.val.drop();
        }
        saved.deinit(allocator);
        uncloneable_ids.deinit(allocator);
        uncloneable_ids = .empty;
        untransferable_ids.deinit(allocator);
        untransferable_ids = .empty;
        default_auto_select_family = true;
        default_auto_select_family_timeout = 250.0;
    }
};
