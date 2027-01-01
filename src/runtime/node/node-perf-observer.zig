// Native node:perf_hooks PerformanceObserver helpers (PerfObserverOpsMod).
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
const Iterator = _zls.Iterator;
const Microtasks = _zls.Microtasks;
const Pack = _zls.Pack;
const PerfEntries = _zls.PerfEntries;
const RtHelpers = _zls.RtHelpers;
const String = _zls.String;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end

pub const PerfObserverOpsMod = struct {
    const eq = std.mem.eql;

    const Slot = struct { id: u64, st: *Collection };

    var next_id: u64 = 1;
    var observers: std.ArrayList(Slot) = .empty;

    fn cleanup() void {
        var saved = observers;
        observers = .empty;
        for (saved.items) |slot| slot.st.drop();
        saved.deinit(allocator);
        next_id = 1;
    }

    fn findState(id: u64) ?*Collection {
        for (observers.items) |slot| if (slot.id == id) return slot.st;
        return null;
    }

    fn appendV(arr: *Collection, item: V) void {
        arr.pushItem(item);
    }

    fn hasType(types_arr: *const Collection, et: []const u8) bool {
        for (types_arr.items) |v| if (v.isStr() and eq(u8, v.asStr().bytes, et)) return true;
        return false;
    }

    fn filterEntries(src: *const Collection, name_f: ?[]const u8, type_f: ?[]const u8) V {
        var out: Pack = .{};
        defer out.free();
        for (src.items) |v| {
            const nm = v.asCol().lookup("name").?.asStr().bytes;
            const et = v.asCol().lookup("entryType").?.asStr().bytes;
            if ((name_f == null or eq(u8, nm, name_f.?)) and (type_f == null or eq(u8, et, type_f.?))) {
                out.add(v.read());
            }
        }
        return Collection.make(true, out.values.items);
    }

    fn listGetEntries(frame: Frame) V {
        defer Builtins.release(frame.args);
        return filterEntries(frame.env[0].asCol(), null, null);
    }

    fn listGetByName(frame: Frame) V {
        defer Builtins.release(frame.args);
        const name_s = RtHelpers.toWebString(Builtins.arg(frame.args, 0));
        defer allocator.free(name_s);
        const tv = Builtins.arg(frame.args, 1);
        const type_s: ?[]u8 = if (tv.isUndef()) null else RtHelpers.toWebString(tv);
        defer if (type_s) |ts| allocator.free(ts);
        return filterEntries(frame.env[0].asCol(), name_s, type_s);
    }

    fn listGetByType(frame: Frame) V {
        defer Builtins.release(frame.args);
        const type_s = RtHelpers.toWebString(Builtins.arg(frame.args, 0));
        defer allocator.free(type_s);
        return filterEntries(frame.env[0].asCol(), null, type_s);
    }

    fn makeEntryList(taken: V) V {
        return Collection.make(false, &.{
            str("getEntries"),       Callable.make(listGetEntries, 0, 0, &.{taken.read()}),
            str("getEntriesByName"), Callable.make(listGetByName, 2, 0, &.{taken.read()}),
            str("getEntriesByType"), Callable.make(listGetByType, 1, 0, &.{taken.read()}),
        });
    }

    fn flushFn(frame: Frame) V {
        if (comptime !feat.async_rt) unreachable else {
            defer Builtins.release(frame.args);
            const id: u64 = @intFromFloat(frame.env[0].asNum());
            const st = findState(id) orelse return .undef;
            st.items[3] = boolean(false);
            if (!st.items[4].asBool() or st.items[2].asCol().items.len == 0) return .undef;
            const taken = st.items[2];
            st.items[2] = Collection.make(true, &.{});
            defer taken.drop();
            const cb = st.items[0].read();
            defer cb.drop();
            cb.asCall().call(&.{ makeEntryList(taken), makeObserverObj(id) }).drop();
            return .undef;
        }
    }

    fn scheduleFlush(id: u64, st: *Collection) void {
        if (comptime !feat.async_rt) return else {
            if (st.items[3].asBool()) return;
            st.items[3] = boolean(true);
            Microtasks.enqueue(.{ .callback = Callable.make(flushFn, 0, 0, &.{num(@floatFromInt(id))}) });
        }
    }

    fn notify(entry_v: V) void {
        if (comptime !feat.async_rt) return else {
            if (!use_arc or observers.items.len == 0) return;
            const et = entry_v.asCol().lookup("entryType").?.asStr().bytes;
            for (observers.items) |slot| {
                const st = slot.st;
                if (!st.items[4].asBool() or !hasType(st.items[1].asCol(), et)) continue;
                appendV(st.items[2].asCol(), entry_v.read());
                scheduleFlush(slot.id, st);
            }
        }
    }

    fn observeFn(frame: Frame) V {
        if (comptime !feat.async_rt) unreachable else {
            defer Builtins.release(frame.args);
            const id: u64 = @intFromFloat(frame.env[0].asNum());
            const st = findState(id) orelse return .undef;
            const opts = Builtins.arg(frame.args, 0);
            if (!opts.isCol() or opts.asCol().kind != .object) {
                return RtHelpers.throwCodeError(
                    "TypeError",
                    "ERR_INVALID_ARG_TYPE",
                    "The \"options\" argument must be of type object",
                );
            }
            const ets_sl = opts.asCol().lookup("entryTypes");
            const typ_sl = opts.asCol().lookup("type");
            const has_ets = ets_sl != null and !ets_sl.?.isUndef();
            const has_typ = typ_sl != null and !typ_sl.?.isUndef();
            if (has_ets == has_typ) {
                return Flow.throwError(
                    "TypeError",
                    "PerformanceObserver.observe requires either entryTypes or type",
                );
            }
            if (has_ets) {
                if (!Iterator.canIterate(ets_sl.?.*) or ets_sl.?.isStr()) {
                    return Flow.throwError("TypeError", "entryTypes must be an iterable");
                }
                var pack: Pack = .{};
                defer pack.free();
                var it = Iterator.initBorrowed(ets_sl.?.*);
                defer it.deinit();
                while (it.next()) |item| {
                    defer item.drop();
                    const s = RtHelpers.toWebString(item);
                    if (eq(u8, s, "mark") or eq(u8, s, "measure") or eq(u8, s, "function")) {
                        pack.add(String.adopt(s));
                    } else {
                        allocator.free(s);
                    }
                }
                if (pending != null) return .undef;
                st.items[1].replace(Collection.make(true, pack.values.items));
            } else {
                const ts = RtHelpers.toWebString(typ_sl.?.*);
                defer allocator.free(ts);
                if ((eq(u8, ts, "mark") or eq(u8, ts, "measure") or eq(u8, ts, "function")) and !hasType(
                    st.items[1].asCol(),
                    ts,
                )) {
                    appendV(st.items[1].asCol(), RtHelpers.makeStr(ts));
                }
                if (opts.asCol().lookup("buffered")) |bs| {
                    if (bs.truthy()) {
                        const existing = PerfEntries.getEntriesSorted(null, ts);
                        defer existing.drop();
                        for (existing.asCol().items) |ev| appendV(st.items[2].asCol(), ev.read());
                        if (st.items[2].asCol().items.len > 0) scheduleFlush(id, st);
                    }
                }
            }
            st.items[4] = boolean(true);
            return .undef;
        }
    }

    fn disconnectFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const st = findState(@intFromFloat(frame.env[0].asNum())) orelse return .undef;
        st.items[4] = boolean(false);
        st.items[3] = boolean(false);
        st.items[1].replace(Collection.make(true, &.{}));
        st.items[2].replace(Collection.make(true, &.{}));
        return .undef;
    }

    fn takeRecordsFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const st = findState(@intFromFloat(frame.env[0].asNum())) orelse return Collection.make(true, &.{});
        const taken = st.items[2];
        st.items[2] = Collection.make(true, &.{});
        return taken;
    }

    fn makeObserverObj(id: u64) V {
        const id_v = num(@floatFromInt(id));
        return Collection.make(false, &.{
            str("\x00tag"),     str("PerformanceObserver"),
            str("observe"),     Callable.make(observeFn, 1, 0, &.{id_v}),
            str("disconnect"),  Callable.make(disconnectFn, 0, 0, &.{id_v}),
            str("takeRecords"), Callable.make(takeRecordsFn, 0, 0, &.{id_v}),
        });
    }

    fn create(args: []const V) V {
        if (comptime !feat.async_rt) {
            Builtins.release(args);
            fail("PerformanceObserver requires async runtime");
        } else {
            if (!use_arc) fail("PerformanceObserver requires ARC");
            defer Builtins.release(args);
            const cb = Builtins.arg(args, 0);
            if (!cb.isCall()) {
                return RtHelpers.throwCodeError(
                    "TypeError",
                    "ERR_INVALID_ARG_TYPE",
                    "The \"callback\" argument must be of type function",
                );
            }
            const id = next_id;
            next_id += 1;
            const st =
                Collection.make(
                    true,
                    &.{
                        cb.read(),
                        Collection.make(true, &.{}),
                        Collection.make(true, &.{}),
                        boolean(false),
                        boolean(false),
                    },
                );
            observers.append(allocator, .{ .id = id, .st = st.asCol() }) catch @panic("out of memory");
            return makeObserverObj(id);
        }
    }

    fn supportedEntryTypes(args: []const V) V {
        defer Builtins.release(args);
        return Collection.make(true, &.{ str("mark"), str("measure"), str("function") });
    }
};
