// Native AsyncContextSnapshot, AsyncLocalStorage, and AsyncHooks bridge (AlsHooksMod).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const AsyncHooksRuntime = _zls.AsyncHooksRuntime;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const Frame = _zls.Frame;
const NodeEvents = _zls.NodeEvents;
const RtHelpers = _zls.RtHelpers;
const V = _zls.V;
const fail = _zls.fail;
const num = _zls.num;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end

pub const AlsHooksMod = struct {
    pub const AsyncCtxSnapshotImpl = struct {
        const Entry = struct { id: u64, val: V };

        refs: usize = 1,
        entries: []Entry,

        fn retain(self: *AsyncCtxSnapshotImpl) *AsyncCtxSnapshotImpl {
            self.refs += 1;
            return self;
        }

        fn release(self: *AsyncCtxSnapshotImpl) void {
            self.refs -= 1;
            if (self.refs != 0) return;
            for (self.entries) |rec| rec.val.drop();
            allocator.free(self.entries);
            allocator.destroy(self);
        }

        fn find(self: *const AsyncCtxSnapshotImpl, id: u64) ?V {
            for (self.entries) |rec| if (rec.id == id) return rec.val;
            return null;
        }

        fn allocSnap(entries: []Entry) *AsyncCtxSnapshotImpl {
            const snap = allocator.create(AsyncCtxSnapshotImpl) catch @panic("out of memory");
            snap.* = .{ .entries = entries };
            return snap;
        }

        fn withEntry(base: ?*AsyncCtxSnapshotImpl, id: u64, val: ?V) ?*AsyncCtxSnapshotImpl {
            const old: []const Entry = if (base) |b| b.entries else &.{};
            var found_idx: ?usize = null;
            for (old, 0..) |rec, i| if (rec.id == id) {
                found_idx = i;
                break;
            };
            if (val == null) {
                if (found_idx == null) {
                    if (base) |b| return b.retain();
                    return null;
                }
                if (old.len <= 1) return null;
                const next_entries = allocator.alloc(Entry, old.len - 1) catch @panic("out of memory");
                var pos: usize = 0;
                for (old, 0..) |rec, i| if (i != found_idx.?) {
                    next_entries[pos] = .{ .id = rec.id, .val = rec.val.read() };
                    pos += 1;
                };
                return allocSnap(next_entries);
            }
            const next_len = if (found_idx != null) old.len else old.len + 1;
            const next_entries = allocator.alloc(Entry, next_len) catch @panic("out of memory");
            for (old, 0..) |rec, i| {
                if (found_idx != null and i == found_idx.?) {
                    next_entries[i] = .{ .id = id, .val = val.?.read() };
                } else {
                    next_entries[i] = .{ .id = rec.id, .val = rec.val.read() };
                }
            }
            if (found_idx == null) next_entries[old.len] = .{ .id = id, .val = val.?.read() };
            return allocSnap(next_entries);
        }
    };

    pub const AsyncLocalRuntimeImpl = struct {
        var current: ?*AsyncCtxSnapshotImpl = null;
        var next_id: u64 = 1;

        fn capture() ?*AsyncCtxSnapshotImpl {
            if (current) |c| return c.retain();
            return null;
        }

        fn dropSnap(s: ?*AsyncCtxSnapshotImpl) void {
            if (s) |p| p.release();
        }

        fn enter(next: ?*AsyncCtxSnapshotImpl) ?*AsyncCtxSnapshotImpl {
            const prev = current;
            if (next) |n| {
                current = n.retain();
            } else {
                current = null;
            }
            return prev;
        }

        fn restore(prev: ?*AsyncCtxSnapshotImpl) void {
            if (current) |c| c.release();
            current = prev;
        }

        fn cleanup() void {
            if (current) |c| c.release();
            current = null;
            AsyncHooksRuntime.cleanup();
        }
    };

    pub const AsyncLocalObjImpl = struct {
        id: u64,
        disabled: bool = false,
        has_default: bool = false,
        default_val: V = .undef,
        name: []u8 = &.{},

        fn deinit(self: *AsyncLocalObjImpl) void {
            self.default_val.drop();
            RtHelpers.freeBytes(allocator, self.name);
            allocator.destroy(self);
        }
    };

    pub const NodeAsyncHooksImpl = struct {
        const eq = std.mem.eql;

        fn createAls(args: []const V) V {
            if (!use_arc) fail("node:async_hooks requires ARC");
            defer Builtins.release(args);
            var has_default = false;
            var default_val: V = .undef;
            var als_name: []u8 = &.{};
            const opts_v = Builtins.arg(args, 0);
            if (!opts_v.isUndef()) {
                if (!opts_v.isCol() or opts_v.asCol().kind != .object) {
                    return RtHelpers.throwCodeError(
                        "TypeError",
                        "ERR_INVALID_ARG_TYPE",
                        "The \"options\" argument must be of type object",
                    );
                }
                if (opts_v.asCol().lookup("defaultValue")) |dv| {
                    has_default = true;
                    default_val = dv.read();
                }
                if (opts_v.asCol().lookup("name")) |nv| {
                    if (!nv.isUndef()) {
                        als_name = RtHelpers.toWebString(nv.*);
                    }
                }
            }
            const obj = allocator.create(AsyncLocalObjImpl) catch @panic("out of memory");
            const id = AsyncLocalRuntimeImpl.next_id;
            AsyncLocalRuntimeImpl.next_id += 1;
            obj.* = .{
                .id = id,
                .has_default = has_default,
                .default_val = default_val,
                .name = als_name,
            };
            return Collection.makeAsyncLocal(obj);
        }

        fn getProperty(als: *const AsyncLocalObjImpl, name: []const u8) V {
            if (eq(u8, name, "name")) return RtHelpers.makeStr(als.name);
            for ([_][]const u8{ "run", "exit", "enterWith", "getStore", "disable" }) |m| {
                if (eq(u8, name, m)) fail("AsyncLocalStorage methods require direct calls");
            }
            return .undef;
        }

        fn method(comptime name: []const u8, base: V, args: []const V) V {
            const als = base.asCol().data.async_local.?;
            if (comptime eq(u8, name, "getStore")) {
                if (als.disabled) {
                    if (als.has_default) return als.default_val.read();
                    return .undef;
                }
                if (AsyncLocalRuntimeImpl.current) |cur| {
                    if (cur.find(als.id)) |val| return val.read();
                }
                if (als.has_default) return als.default_val.read();
                return .undef;
            }

            if (comptime eq(u8, name, "disable")) {
                als.disabled = true;
                if (AsyncLocalRuntimeImpl.current) |cur| {
                    AsyncLocalRuntimeImpl.restore(AsyncCtxSnapshotImpl.withEntry(cur, als.id, null));
                }
                return .undef;
            }
            if (comptime eq(u8, name, "enterWith")) {
                als.disabled = false;
                AsyncLocalRuntimeImpl.restore(
                    AsyncCtxSnapshotImpl.withEntry(
                        AsyncLocalRuntimeImpl.current,
                        als.id,
                        Builtins.arg(args, 0),
                    ),
                );
                return .undef;
            }

            if (comptime eq(u8, name, "run") or eq(u8, name, "exit")) {
                const is_run = comptime eq(u8, name, "run");
                const cb = Builtins.arg(args, if (is_run) 1 else 0);
                if (!cb.isCall()) {
                    return RtHelpers.throwCodeError(
                        "TypeError",
                        "ERR_INVALID_ARG_TYPE",
                        "The \"callback\" argument must be of type function",
                    );
                }
                if (is_run) als.disabled = false;
                const entry_val: ?V = blk: {
                    if (is_run) break :blk Builtins.arg(args, 0);
                    if (als.has_default) break :blk .undef;
                    break :blk null;
                };
                const next = AsyncCtxSnapshotImpl.withEntry(
                    AsyncLocalRuntimeImpl.current,
                    als.id,
                    entry_val,
                );
                const prev = AsyncLocalRuntimeImpl.enter(next);
                defer {
                    AsyncLocalRuntimeImpl.restore(prev);
                    AsyncLocalRuntimeImpl.dropSnap(next);
                }
                const start: usize = if (is_run) 2 else 1;
                const cb_args = if (args.len > start) args[start..] else &.{};
                return NodeEvents.callBorrowed(cb.asCall(), cb_args);
            }
            fail("unsupported AsyncLocalStorage method");
        }

        fn capturePairsArray() V {
            const cur = AsyncLocalRuntimeImpl.current orelse return Collection.make(true, &.{});
            if (cur.entries.len == 0) return Collection.make(true, &.{});
            const items = allocator.alloc(V, cur.entries.len * 2) catch @panic("out of memory");
            defer allocator.free(items);
            for (cur.entries, 0..) |rec, i| {
                items[i * 2] = num(@floatFromInt(rec.id));
                items[i * 2 + 1] = rec.val.read();
            }
            return Collection.make(true, items);
        }

        fn buildSnapFromPairs(pairs: *Collection) ?*AsyncCtxSnapshotImpl {
            const n = pairs.items.len / 2;
            if (n == 0) return null;
            const entries = allocator.alloc(AsyncCtxSnapshotImpl.Entry, n) catch @panic("out of memory");
            for (0..n) |i| {
                entries[i] = .{
                    .id = @intFromFloat(pairs.items[i * 2].asNum()),
                    .val = pairs.items[i * 2 + 1].read(),
                };
            }
            return AsyncCtxSnapshotImpl.allocSnap(entries);
        }

        fn alsSnapshotRunner(frame: Frame) V {
            const fn_v = Builtins.arg(frame.args, 0);
            if (!fn_v.isCall()) {
                Builtins.release(frame.args);
                return RtHelpers.throwCodeError(
                    "TypeError",
                    "ERR_INVALID_ARG_TYPE",
                    "The \"fn\" argument must be of type function",
                );
            }
            defer fn_v.drop();
            const snap = buildSnapFromPairs(frame.env[0].asCol());
            const prev = AsyncLocalRuntimeImpl.enter(snap);
            defer {
                AsyncLocalRuntimeImpl.restore(prev);
                AsyncLocalRuntimeImpl.dropSnap(snap);
            }
            const cb_args = if (frame.args.len > 1) frame.args[1..] else &.{};
            return fn_v.asCall().call(cb_args);
        }

        fn alsBoundRunner(frame: Frame) V {
            const snap = buildSnapFromPairs(frame.env[1].asCol());
            const prev = AsyncLocalRuntimeImpl.enter(snap);
            defer {
                AsyncLocalRuntimeImpl.restore(prev);
                AsyncLocalRuntimeImpl.dropSnap(snap);
            }
            return frame.env[0].asCall().callWithReceiver(frame.receiver, frame.args);
        }

        fn snapshot(args: []const V) V {
            if (!use_arc) fail("node:async_hooks requires ARC");
            defer Builtins.release(args);
            return Callable.make(alsSnapshotRunner, 64, 0, &.{capturePairsArray()});
        }

        fn bind(args: []const V) V {
            if (!use_arc) fail("node:async_hooks requires ARC");
            defer Builtins.release(args);
            const fn_v = Builtins.arg(args, 0);
            if (!fn_v.isCall()) {
                return RtHelpers.throwCodeError(
                    "TypeError",
                    "ERR_INVALID_ARG_TYPE",
                    "The \"fn\" argument must be of type function",
                );
            }
            return Callable.make(alsBoundRunner, 64, 0, &.{ fn_v.read(), capturePairsArray() });
        }
    };
};
