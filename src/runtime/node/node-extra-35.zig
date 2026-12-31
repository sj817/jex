// Stage 7 extra runtime modules: HTTP header validation, util.aborted/transferableAbort*, TracingChannel, and PerformanceObserver.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const AbortBuiltin = _zls.AbortBuiltin;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const Iterator = _zls.Iterator;
const Microtasks = _zls.Microtasks;
const NodeDiagChannel = _zls.NodeDiagChannel;
const Pack = _zls.Pack;
const PerfEntries = _zls.PerfEntries;
const PromiseBuiltin = _zls.PromiseBuiltin;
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
pub const HttpValidation = struct {
    fn isTokenChar(b: u8) bool {
        return std.ascii.isAlphabetic(b) or (b >= '0' and b <= '9') or std.mem.indexOfScalar(u8, "!#$%&'*+-.^_`|~", b) != null;
    }
    fn validateHeaderName(args: []const V) V {
        defer Builtins.release(args);
        const name_v = Builtins.arg(args, 0);
        if (name_v != .str or name_v.str.bytes.len == 0) return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_HTTP_TOKEN", "Header name must be a valid HTTP token");
        for (name_v.str.bytes) |b| if (!isTokenChar(b)) return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_HTTP_TOKEN", "Header name must be a valid HTTP token");
        return .undef;
    }
    fn hasInvalidHeaderChars(s: []const u8) bool {
        var i: usize = 0;
        while (i < s.len) {
            const b = s[i];
            if (b < 0x80) {
                if ((b < 0x20 and b != '\t') or b == 0x7f) return true;
                i += 1;
            } else {
                const n = std.unicode.utf8ByteSequenceLength(b) catch return true;
                if (i + n > s.len or (std.unicode.utf8Decode(s[i..][0..n]) catch return true) > 0xff) return true;
                i += n;
            }
        }
        return false;
    }
    fn checkHeaderVal(v: V) bool {
        if (v == .str) return !hasInvalidHeaderChars(v.str.bytes);
        if (v == .collection and v.collection.kind == .array) {
            for (v.collection.items) |it| if (!checkHeaderVal(it)) return false;
            return true;
        }
        if (comptime feat.url) {
            if (v == .collection and (v.collection.kind == .url or v.collection.kind == .search_params)) {
                const text = RtHelpers.toWebString(v);
                defer allocator.free(text);
                return !hasInvalidHeaderChars(text);
            }
        }
        return true;
    }
    fn validateHeaderValue(args: []const V) V {
        defer Builtins.release(args);
        const val_v = Builtins.arg(args, 1);
        if (val_v == .undef) return RtHelpers.throwCodeError("TypeError", "ERR_HTTP_INVALID_HEADER_VALUE", "Invalid value \"undefined\" for header");
        if (!checkHeaderVal(val_v)) return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_CHAR", "Invalid character in header content");
        return .undef;
    }
    fn maxHeaderSize(args: []const V) V {
        defer Builtins.release(args);
        return num(16384);
    }
};

pub const UtilAborted = struct {
    fn onAbortedResolve(frame: Frame) V {
        if (comptime !feat.async_rt) unreachable else {
            defer frame.releaseExtra(1);
            PromiseBuiltin.resolvePromise(frame.env[0].collection, Builtins.arg(frame.args, 0));
            return .undef;
        }
    }
    fn aborted(args: []const V) V {
        if (comptime !feat.async_rt or !feat.events) {
            Builtins.release(args);
            fail("util.aborted requires async runtime and events");
        } else {
            if (!use_arc) fail("util.aborted requires ARC");
            defer Builtins.release(args);
            const p = Collection.makePromise();
            const sig_v = Builtins.arg(args, 0);
            if (sig_v != .collection or sig_v.collection.kind != .abort_signal) {
                const err = Collection.make(false, &.{ str("name"), str("TypeError"), str("message"), str("The \"signal\" argument must be an instance of AbortSignal"), str("code"), str("ERR_INVALID_ARG_TYPE") });
                err.collection.is_error = true;
                PromiseBuiltin.rejectPromise(p.collection, err);
                return p;
            }
            const sig = sig_v.collection.data.abort_signal.?;
            if (sig.aborted) {
                PromiseBuiltin.resolvePromise(p.collection, .undef);
                return p;
            }
            const on_abort = Callable.make(onAbortedResolve, 1, 0, &.{p.read()});
            defer on_abort.drop();
            sig.addListener(sig_v.collection, "abort", on_abort, true);
            return p;
        }
    }
    fn transferableAbortSignal(args: []const V) V {
        if (comptime !feat.events) {
            Builtins.release(args);
            fail("util.transferableAbortSignal requires events");
        } else {
            defer Builtins.release(args);
            const sig_v = Builtins.arg(args, 0);
            if (sig_v != .collection or sig_v.collection.kind != .abort_signal) return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"signal\" argument must be an instance of AbortSignal");
            return sig_v.read();
        }
    }
    fn transferableAbortController(args: []const V) V {
        if (comptime !feat.events) {
            Builtins.release(args);
            fail("util.transferableAbortController requires events");
        } else return AbortBuiltin.controllerNew(args);
    }
};

pub const TracingChannelOps = struct {
    const ch_keys = [_][]const u8{ "start", "end", "asyncStart", "asyncEnd", "error" };

    fn callWithThis(cb: Callable, this_arg: V, borrowed_args: []const V) V {
        if (borrowed_args.len <= 16) {
            var buf: [16]V = undefined;
            for (borrowed_args, 0..) |v, i| buf[i] = v.read();
            return cb.callWithReceiver(this_arg, buf[0..borrowed_args.len]);
        }
        const buf = allocator.alloc(V, borrowed_args.len) catch @panic("out of memory");
        defer allocator.free(buf);
        for (borrowed_args, 0..) |v, i| buf[i] = v.read();
        return cb.callWithReceiver(this_arg, buf);
    }
    fn getChannel(tc_col: *Collection, key: []const u8) ?*Collection {
        if (tc_col.lookup(key)) |sl| if (sl.* == .collection and sl.collection.kind == .diag_channel) return sl.collection;
        return null;
    }
    fn publishCh(tc_col: *Collection, key: []const u8, ctx_v: V) void {
        if (comptime !feat.als_diag) return;
        const ch = getChannel(tc_col, key) orelse return;
        NodeDiagChannel.method("publish", .{ .collection = ch }, &.{ctx_v}).drop();
    }
    fn setCtxProp(ctx_v: V, key: []const u8, val: V) void {
        if (ctx_v == .collection and ctx_v.collection.kind == .object) Collection.define(ctx_v, str(key), val) else val.drop();
    }
    fn hasAnySub(tc_col: *Collection) bool {
        if (comptime !feat.als_diag) return false;
        for (ch_keys) |k| if (getChannel(tc_col, k)) |ch| if (ch.data.diag_channel.?.subscribers.items.len > 0) return true;
        return false;
    }
    fn hasSubscribersFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        if (frame.receiver != .collection or frame.receiver.collection.kind != .object) return Flow.throwError("TypeError", "Illegal invocation");
        return boolean(hasAnySub(frame.receiver.collection));
    }
    fn subUnsubCommon(frame: Frame, comptime is_sub: bool) V {
        if (comptime !feat.als_diag) unreachable else {
            defer Builtins.release(frame.args);
            if (frame.receiver != .collection or frame.receiver.collection.kind != .object) return Flow.throwError("TypeError", "Illegal invocation");
            const subs = Builtins.arg(frame.args, 0);
            if (subs != .collection or subs.collection.kind != .object) return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"subscribers\" argument must be of type object");
            const tc_col = frame.receiver.collection;
            var all_ok = true;
            for (ch_keys) |k| {
                const sl = subs.collection.lookup(k) orelse continue;
                if (sl.* == .undef) continue;
                const ch = getChannel(tc_col, k) orelse continue;
                if (is_sub) {
                    NodeDiagChannel.addSubscriber(ch, sl.*).drop();
                    if (pending != null) return .undef;
                } else {
                    if (!NodeDiagChannel.requireSub(sl.*)) return .undef;
                    if (!NodeDiagChannel.removeSubscriber(ch, sl.*).truth()) all_ok = false;
                }
            }
            return if (is_sub) .undef else boolean(all_ok);
        }
    }
    fn subscribeFn(frame: Frame) V {
        return subUnsubCommon(frame, true);
    }
    fn unsubscribeFn(frame: Frame) V {
        return subUnsubCommon(frame, false);
    }
    fn finishSyncErr(tc_col: *Collection, ctx_v: V, err: V) V {
        setCtxProp(ctx_v, "error", err.read());
        if (pending == null) publishCh(tc_col, "error", ctx_v);
        if (pending == null) publishCh(tc_col, "end", ctx_v);
        if (pending == null) pending = err else err.drop();
        return .undef;
    }
    fn tracePromiseOk(frame: Frame) V {
        if (comptime !feat.als_diag or !feat.async_rt) unreachable else {
            defer frame.releaseExtra(1);
            const val = Builtins.arg(frame.args, 0);
            setCtxProp(frame.env[1], "result", val.read());
            if (pending == null) publishCh(frame.env[0].collection, "asyncStart", frame.env[1]);
            if (pending == null) publishCh(frame.env[0].collection, "asyncEnd", frame.env[1]);
            if (pending != null) {
                val.drop();
                return .undef;
            }
            return val;
        }
    }
    fn tracePromiseErr(frame: Frame) V {
        if (comptime !feat.als_diag or !feat.async_rt) unreachable else {
            defer frame.releaseExtra(1);
            const err = Builtins.arg(frame.args, 0);
            setCtxProp(frame.env[1], "error", err.read());
            if (pending == null) publishCh(frame.env[0].collection, "asyncStart", frame.env[1]);
            if (pending == null) publishCh(frame.env[0].collection, "error", frame.env[1]);
            if (pending == null) publishCh(frame.env[0].collection, "asyncEnd", frame.env[1]);
            if (pending == null) pending = err else err.drop();
            return .undef;
        }
    }
    fn traceCommon(frame: Frame, comptime is_promise: bool) V {
        if (comptime !feat.als_diag or (is_promise and !feat.async_rt)) {
            Builtins.release(frame.args);
            fail("TracingChannel requires diagnostics_channel and async runtime");
        } else {
            defer Builtins.release(frame.args);
            if (frame.receiver != .collection or frame.receiver.collection.kind != .object) return Flow.throwError("TypeError", "Illegal invocation");
            const fn_v = Builtins.arg(frame.args, 0);
            if (fn_v != .callable) return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"fn\" argument must be of type function");
            const tc_col = frame.receiver.collection;
            const rest = if (frame.args.len > 3) frame.args[3..] else &.{};
            if (!hasAnySub(tc_col)) return callWithThis(fn_v.callable, Builtins.arg(frame.args, 2), rest);
            const ctx_arg = Builtins.arg(frame.args, 1);
            const ctx_v = if (ctx_arg == .undef) Collection.make(false, &.{}) else ctx_arg.read();
            defer ctx_v.drop();
            publishCh(tc_col, "start", ctx_v);
            if (pending != null) return .undef;
            const res = callWithThis(fn_v.callable, Builtins.arg(frame.args, 2), rest);
            if (pending != null) {
                res.drop();
                return finishSyncErr(tc_col, ctx_v, Flow.caught());
            }
            if (!is_promise) setCtxProp(ctx_v, "result", res.read());
            if (pending == null) publishCh(tc_col, "end", ctx_v);
            if (pending != null) {
                res.drop();
                return .undef;
            }
            if (comptime !is_promise) return res else {
                const p = PromiseBuiltin.resolveValue(res);
                defer p.drop();
                const on_f = Callable.make(tracePromiseOk, 1, 0, &.{ tc_col.read(), ctx_v.read() });
                const on_r = Callable.make(tracePromiseErr, 1, 0, &.{ tc_col.read(), ctx_v.read() });
                defer on_f.drop();
                defer on_r.drop();
                return PromiseBuiltin.thenMethod(p, &.{ on_f, on_r });
            }
        }
    }
    fn traceSyncFn(frame: Frame) V {
        return traceCommon(frame, false);
    }
    fn tracePromiseFn(frame: Frame) V {
        return traceCommon(frame, true);
    }
    fn create(args: []const V) V {
        if (comptime !feat.als_diag) {
            Builtins.release(args);
            fail("node:diagnostics_channel requires als_diag");
        } else {
            if (!use_arc) fail("node:diagnostics_channel requires ARC");
            defer Builtins.release(args);
            const arg0 = Builtins.arg(args, 0);
            var chs: [5]V = @splat(.undef);
            if (arg0 == .str) {
                for (ch_keys, 0..) |k, i| {
                    const nm = std.mem.concat(allocator, u8, &.{ "tracing:", arg0.str.bytes, ":", k }) catch @panic("out of memory");
                    chs[i] = NodeDiagChannel.channel(&.{String.adopt(nm)});
                }
            } else if (arg0 == .collection and arg0.collection.kind == .object) {
                for (ch_keys, 0..) |k, i| {
                    const sl = arg0.collection.lookup(k) orelse continue;
                    if (sl.* == .collection and sl.collection.kind == .diag_channel) chs[i] = sl.read();
                }
            } else return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"nameOrChannels\" argument must be of type string or an object");
            return Collection.make(false, &.{
                str("\x00tag"),              str("TracingChannel"),
                str("start"),                chs[0],
                str("end"),                  chs[1],
                str("asyncStart"),           chs[2],
                str("asyncEnd"),             chs[3],
                str("error"),                chs[4],
                str("\x00g:hasSubscribers"), Callable.make(hasSubscribersFn, 0, 0, &.{}),
                str("subscribe"),            Callable.make(subscribeFn, 1, 0, &.{}),
                str("unsubscribe"),          Callable.make(unsubscribeFn, 1, 0, &.{}),
                str("traceSync"),            Callable.make(traceSyncFn, 3, 0, &.{}),
                str("tracePromise"),         Callable.make(tracePromiseFn, 3, 0, &.{}),
            });
        }
    }
};

pub const PerfObserverOps = struct {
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
        for (types_arr.items) |v| if (v == .str and eq(u8, v.str.bytes, et)) return true;
        return false;
    }
    fn filterEntries(src: *const Collection, name_f: ?[]const u8, type_f: ?[]const u8) V {
        var out: Pack = .{};
        defer out.free();
        for (src.items) |v| {
            const nm = v.collection.lookup("name").?.str.bytes;
            const et = v.collection.lookup("entryType").?.str.bytes;
            if ((name_f == null or eq(u8, nm, name_f.?)) and (type_f == null or eq(u8, et, type_f.?))) out.add(v.read());
        }
        return Collection.make(true, out.values.items);
    }
    fn listGetEntries(frame: Frame) V {
        defer Builtins.release(frame.args);
        return filterEntries(frame.env[0].collection, null, null);
    }
    fn listGetByName(frame: Frame) V {
        defer Builtins.release(frame.args);
        const name_s = RtHelpers.toWebString(Builtins.arg(frame.args, 0));
        defer allocator.free(name_s);
        const tv = Builtins.arg(frame.args, 1);
        const type_s: ?[]u8 = if (tv == .undef) null else RtHelpers.toWebString(tv);
        defer if (type_s) |ts| allocator.free(ts);
        return filterEntries(frame.env[0].collection, name_s, type_s);
    }
    fn listGetByType(frame: Frame) V {
        defer Builtins.release(frame.args);
        const type_s = RtHelpers.toWebString(Builtins.arg(frame.args, 0));
        defer allocator.free(type_s);
        return filterEntries(frame.env[0].collection, null, type_s);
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
            const id: u64 = @intFromFloat(frame.env[0].num);
            const st = findState(id) orelse return .undef;
            st.items[3] = boolean(false);
            if (!st.items[4].boolean or st.items[2].collection.items.len == 0) return .undef;
            const taken = st.items[2];
            st.items[2] = Collection.make(true, &.{});
            defer taken.drop();
            const cb = st.items[0].read();
            defer cb.drop();
            cb.callable.call(&.{ makeEntryList(taken), makeObserverObj(id) }).drop();
            return .undef;
        }
    }
    fn scheduleFlush(id: u64, st: *Collection) void {
        if (comptime !feat.async_rt) return else {
            if (st.items[3].boolean) return;
            st.items[3] = boolean(true);
            Microtasks.enqueue(.{ .callback = Callable.make(flushFn, 0, 0, &.{num(@floatFromInt(id))}) });
        }
    }
    fn notify(entry_v: V) void {
        if (comptime !feat.async_rt) return else {
            if (!use_arc or observers.items.len == 0) return;
            const et = entry_v.collection.lookup("entryType").?.str.bytes;
            for (observers.items) |slot| {
                const st = slot.st;
                if (!st.items[4].boolean or !hasType(st.items[1].collection, et)) continue;
                appendV(st.items[2].collection, entry_v.read());
                scheduleFlush(slot.id, st);
            }
        }
    }
    fn observeFn(frame: Frame) V {
        if (comptime !feat.async_rt) unreachable else {
            defer Builtins.release(frame.args);
            const id: u64 = @intFromFloat(frame.env[0].num);
            const st = findState(id) orelse return .undef;
            const opts = Builtins.arg(frame.args, 0);
            if (opts != .collection or opts.collection.kind != .object) return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"options\" argument must be of type object");
            const ets_sl = opts.collection.lookup("entryTypes");
            const typ_sl = opts.collection.lookup("type");
            const has_ets = ets_sl != null and ets_sl.?.* != .undef;
            const has_typ = typ_sl != null and typ_sl.?.* != .undef;
            if (has_ets == has_typ) return Flow.throwError("TypeError", "PerformanceObserver.observe requires either entryTypes or type");
            if (has_ets) {
                if (!Iterator.canIterate(ets_sl.?.*) or ets_sl.?.* == .str) return Flow.throwError("TypeError", "entryTypes must be an iterable");
                var pack: Pack = .{};
                defer pack.free();
                var it = Iterator.initBorrowed(ets_sl.?.*);
                defer it.deinit();
                while (it.next()) |item| {
                    defer item.drop();
                    const s = RtHelpers.toWebString(item);
                    if (eq(u8, s, "mark") or eq(u8, s, "measure") or eq(u8, s, "function")) pack.add(String.adopt(s)) else allocator.free(s);
                }
                if (pending != null) return .undef;
                st.items[1].replace(Collection.make(true, pack.values.items));
            } else {
                const ts = RtHelpers.toWebString(typ_sl.?.*);
                defer allocator.free(ts);
                if ((eq(u8, ts, "mark") or eq(u8, ts, "measure") or eq(u8, ts, "function")) and !hasType(st.items[1].collection, ts)) appendV(st.items[1].collection, RtHelpers.makeStr(ts));
                if (opts.collection.lookup("buffered")) |bs| {
                    if (bs.truthy()) {
                        const existing = PerfEntries.getEntriesSorted(null, ts);
                        defer existing.drop();
                        for (existing.collection.items) |ev| appendV(st.items[2].collection, ev.read());
                        if (st.items[2].collection.items.len > 0) scheduleFlush(id, st);
                    }
                }
            }
            st.items[4] = boolean(true);
            return .undef;
        }
    }
    fn disconnectFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const st = findState(@intFromFloat(frame.env[0].num)) orelse return .undef;
        st.items[4] = boolean(false);
        st.items[3] = boolean(false);
        st.items[1].replace(Collection.make(true, &.{}));
        st.items[2].replace(Collection.make(true, &.{}));
        return .undef;
    }
    fn takeRecordsFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const st = findState(@intFromFloat(frame.env[0].num)) orelse return Collection.make(true, &.{});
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
            if (cb != .callable) return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"callback\" argument must be of type function");
            const id = next_id;
            next_id += 1;
            const st = Collection.make(true, &.{ cb.read(), Collection.make(true, &.{}), Collection.make(true, &.{}), boolean(false), boolean(false) });
            observers.append(allocator, .{ .id = id, .st = st.collection }) catch @panic("out of memory");
            return makeObserverObj(id);
        }
    }
    fn supportedEntryTypes(args: []const V) V {
        defer Builtins.release(args);
        return Collection.make(true, &.{ str("mark"), str("measure"), str("function") });
    }
};
