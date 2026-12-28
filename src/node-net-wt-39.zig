// Native Stage 11 node:net autoSelectFamily defaults and node:worker_threads extras.
const NodeNetWt39 = struct {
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
        if (val != .boolean) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"value\" argument must be of type boolean",
            );
        }
        default_auto_select_family = val.boolean;
        return .undef;
    }

    fn getDefaultAutoSelectFamilyAttemptTimeout(args: []const V) V {
        defer Builtins.release(args);
        return num(default_auto_select_family_timeout);
    }

    fn setDefaultAutoSelectFamilyAttemptTimeout(args: []const V) V {
        defer Builtins.release(args);
        const val = Builtins.arg(args, 0);
        if (val != .num) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"value\" argument must be of type number",
            );
        }
        const x = val.num;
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
        if (val == .undef) {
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
        const norm_key = if (key == .num and key.num == 0.0) num(0.0) else key;
        env_entries.append(allocator, .{
            .key = norm_key.read(),
            .val = val.read(),
        }) catch @panic("out of memory");
        return .undef;
    }

    fn getEnvironmentData(args: []const V) V {
        defer Builtins.release(args);
        const key = Builtins.arg(args, 0);
        if (findEnvEntry(key)) |idx| return env_entries.items[idx].val.read();
        return .undef;
    }

    fn isMarkableObj(v: V) bool {
        if (v != .collection) return false;
        const k = v.collection.kind;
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
        if (isMarkableObj(obj)) addId(&uncloneable_ids, obj.collection.id);
        return .undef;
    }

    fn markAsUntransferable(args: []const V) V {
        defer Builtins.release(args);
        const obj = Builtins.arg(args, 0);
        if (isMarkableObj(obj)) addId(&untransferable_ids, obj.collection.id);
        return .undef;
    }

    fn isMarkedAsUntransferable(args: []const V) V {
        defer Builtins.release(args);
        const obj = Builtins.arg(args, 0);
        return boolean(isMarkableObj(obj) and hasId(&untransferable_ids, obj.collection.id));
    }

    fn isMarkedAsUncloneable(val: V) bool {
        return isMarkableObj(val) and hasId(&uncloneable_ids, val.collection.id);
    }

    fn receiveMessageOnPort(args: []const V) V {
        if (comptime !feat.mc) {
            Builtins.release(args);
            fail("worker_threads.receiveMessageOnPort requires MessageChannel runtime");
        } else {
            defer Builtins.release(args);
            const port_v = Builtins.arg(args, 0);
            if (port_v != .collection or port_v.collection.kind != .message_port) {
                return RtHelpers.throwCodeError(
                    "TypeError",
                    "ERR_INVALID_ARG_TYPE",
                    "The \"port\" argument must be an instance of MessagePort",
                );
            }
            const mp = port_v.collection.message_port.?;
            if (mp.queue.items.len == 0) return .undef;
            const msg = mp.queue.orderedRemove(0);
            if (mp.queue.items.len == 0) MessageChannelRuntime.unmarkPending(port_v.collection);
            return Collection.make(false, &.{ str("message"), msg });
        }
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
