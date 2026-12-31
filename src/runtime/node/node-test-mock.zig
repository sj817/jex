// Native node:test mock runtime: TestMockObj, mock.fn, mock.method, restoreAll, reset, and MockFunctionContext.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const CollectionOps = _zls.CollectionOps;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const RtHelpers = _zls.RtHelpers;
const V = _zls.V;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const TestMockObj = struct {
    const OnceImpl = struct { cb: V, on_call: ?usize };

    orig_fn: V = .undef,
    impl_fn: V = .undef,
    once_queue: std.ArrayList(OnceImpl) = .empty,
    calls: std.ArrayList(V) = .empty,
    target_obj: ?*Collection = null,
    target_prop: []u8 = &.{},
    restored: bool = false,

    fn deinit(self: *TestMockObj) void {
        const orig = self.orig_fn;
        const impl = self.impl_fn;
        var once_q = self.once_queue;
        var call_list = self.calls;
        const tgt = self.target_obj;
        const prop = self.target_prop;
        self.orig_fn = .undef;
        self.impl_fn = .undef;
        self.once_queue = .empty;
        self.calls = .empty;
        self.target_obj = null;
        self.target_prop = &.{};
        orig.drop();
        impl.drop();
        for (once_q.items) |it| it.cb.drop();
        once_q.deinit(allocator);
        for (call_list.items) |rec| rec.drop();
        call_list.deinit(allocator);
        if (tgt) |c| c.drop();
        RtHelpers.freeBytes(allocator, prop);
        allocator.destroy(self);
    }

    fn reaches(self: *const TestMockObj, target: *Collection) bool {
        if (self.orig_fn.storage()) |n| if (n.reaches(target)) return true;
        if (self.impl_fn.storage()) |n| if (n.reaches(target)) return true;
        for (self.once_queue.items) |it| {
            if (it.cb.storage()) |n| if (n.reaches(target)) return true;
        }
        for (self.calls.items) |rec| {
            if (rec.storage()) |n| if (n.reaches(target)) return true;
        }
        if (self.target_obj) |c| if (c.reaches(target)) return true;
        return false;
    }
};

pub const NodeTestMock = struct {
    const eq = std.mem.eql;

    var tracked: std.ArrayList(*Collection) = .empty;

    fn clearOnceQueue(m: *TestMockObj) void {
        var saved = m.once_queue;
        m.once_queue = .empty;
        for (saved.items) |it| it.cb.drop();
        saved.deinit(allocator);
    }

    fn clearCalls(m: *TestMockObj) void {
        var saved = m.calls;
        m.calls = .empty;
        for (saved.items) |rec| rec.drop();
        saved.deinit(allocator);
    }

    fn clearAllRefs(m: *TestMockObj) void {
        const orig = m.orig_fn;
        const impl = m.impl_fn;
        m.orig_fn = .undef;
        m.impl_fn = .undef;
        orig.drop();
        impl.drop();
        clearOnceQueue(m);
        clearCalls(m);
    }

    fn restoreOne(m: *TestMockObj) void {
        const orig_copy: V = if (m.orig_fn == .callable) m.orig_fn.read() else .undef;
        m.impl_fn.replace(orig_copy);
        clearOnceQueue(m);
        if (!m.restored) {
            if (m.target_obj) |tgt| {
                m.restored = true;
                m.target_obj = null;
                defer tgt.drop();
                if (!tgt.is_frozen) {
                    if (tgt.lookup(m.target_prop)) |slot| {
                        slot.replace(m.orig_fn.read());
                    } else if (tgt.is_extensible) {
                        tgt.appendPair(RtHelpers.makeStr(m.target_prop), m.orig_fn.read());
                    }
                }
            }
        }
    }

    fn restoreAllInternal() void {
        var i = tracked.items.len;
        while (i > 0) {
            i -= 1;
            restoreOne(tracked.items[i].data.test_mock.?);
        }
    }

    fn cleanup() void {
        var saved = tracked;
        tracked = .empty;
        var i = saved.items.len;
        while (i > 0) {
            i -= 1;
            const mock_col = saved.items[i];
            const m = mock_col.data.test_mock.?;
            restoreOne(m);
            clearAllRefs(m);
            mock_col.drop();
        }
        saved.deinit(allocator);
    }

    fn makeArgsArray(args: []const V) V {
        if (args.len == 0) return Collection.make(true, &.{});
        const copies = allocator.alloc(V, args.len) catch @panic("out of memory");
        defer allocator.free(copies);
        for (args, 0..) |a, i| copies[i] = a.read();
        return Collection.make(true, copies);
    }

    fn pushCallRecord(m: *TestMockObj, args_arr: V, res_v: V, err_v: V) void {
        const rec = Collection.make(false, &.{
            str("arguments"), args_arr,
            str("result"),    res_v,
            str("error"),     err_v,
            str("target"),    .undef,
            str("this"),      .undef,
        });
        m.calls.append(allocator, rec) catch @panic("out of memory");
    }

    fn pickCallable(m: *TestMockObj, call_idx: usize) ?V {
        for (m.once_queue.items, 0..) |item, idx| {
            if (item.on_call == null or item.on_call.? == call_idx) {
                return m.once_queue.orderedRemove(idx).cb;
            }
        }
        if (m.impl_fn == .callable) return m.impl_fn.read();
        if (m.orig_fn == .callable) return m.orig_fn.read();
        return null;
    }

    fn invokeMock(frame: Frame) V {
        const mock_col = frame.env[0].collection;
        const keep_col = mock_col.read();
        defer keep_col.drop();
        const m = mock_col.data.test_mock.?;
        const args_arr = makeArgsArray(frame.args);
        const call_idx = m.calls.items.len;
        const chosen = pickCallable(m, call_idx) orelse {
            Builtins.release(frame.args);
            pushCallRecord(m, args_arr, .undef, .undef);
            return .undef;
        };
        defer chosen.drop();
        const res = chosen.callable.call(frame.args);
        if (pending != null) {
            res.drop();
            const err_copy = pending.?.read();
            pushCallRecord(m, args_arr, .undef, err_copy);
            return .undef;
        }
        pushCallRecord(m, args_arr, res.read(), .undef);
        return res;
    }

    fn getMockProp(c: Callable) ?V {
        if (c.code == &invokeMock) {
            if (c.env) |env| {
                if (env.items.len > 0) return env.items[0].read();
            }
        }
        return null;
    }

    fn createMockFn(orig: V, impl: V, target_obj: ?*Collection, target_prop: []const u8) V {
        const m = allocator.create(TestMockObj) catch @panic("out of memory");
        m.* = .{
            .orig_fn = if (orig == .callable) orig.read() else .undef,
            .impl_fn = if (impl == .callable) impl.read() else .undef,
            .target_obj = if (target_obj) |c| c.read().collection else null,
            .target_prop = RtHelpers.dupeBytes(allocator, target_prop),
        };
        const mock_v = Collection.makePtr(.test_mock, "test_mock", m);
        tracked.append(allocator, mock_v.read().collection) catch @panic("out of memory");
        return Callable.make(invokeMock, 64, 0, &.{mock_v});
    }

    fn fnCall(args: []const V) V {
        if (!use_arc) fail("node:test mock requires ARC");
        defer Builtins.release(args);
        const a0 = Builtins.arg(args, 0);
        const a1 = Builtins.arg(args, 1);
        var orig: V = .undef;
        var impl: V = .undef;
        if (a0 == .callable) {
            orig = a0;
            if (a1 == .callable) {
                impl = a1;
            } else if (a1 == .undef or (a1 == .collection and a1.collection.kind == .object)) {
                impl = a0;
            } else {
                return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"implementation\" argument must be of type function");
            }
        } else if (a0 == .undef or (a0 == .collection and a0.collection.kind == .object)) {
            if (a1 == .callable) impl = a1;
        } else {
            return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"original\" argument must be of type function");
        }
        return createMockFn(orig, impl, null, "");
    }

    fn methodCall(args: []const V) V {
        if (!use_arc) fail("node:test mock requires ARC");
        defer Builtins.release(args);
        const obj_v = Builtins.arg(args, 0);
        if (obj_v != .collection or obj_v.collection.kind != .object) {
            return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"object\" argument must be an object");
        }
        const prop_v = Builtins.arg(args, 1);
        if (prop_v != .str) {
            return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"methodName\" argument must be of type string");
        }
        const slot = obj_v.collection.lookup(prop_v.str.bytes) orelse {
            return Flow.throwError("TypeError", "Cannot mock a non-existent method");
        };
        if (slot.* != .callable) {
            return Flow.throwError("TypeError", "The property to mock must be a function");
        }
        const orig = slot.read();
        defer orig.drop();
        const a2 = Builtins.arg(args, 2);
        const impl = if (a2 == .callable) a2 else orig;
        const mock_fn = createMockFn(.undef, .undef, null, prop_v.str.bytes);
        CollectionOps.define(obj_v, prop_v.read(), mock_fn.read());
        if (pending != null) {
            tracked.pop().?.drop();
            mock_fn.drop();
            return .undef;
        }
        const m = mock_fn.callable.env.?.items[0].collection.data.test_mock.?;
        m.orig_fn = orig.read();
        m.impl_fn = impl.read();
        m.target_obj = obj_v.collection.read().collection;
        return mock_fn;
    }

    fn restoreAll(args: []const V) V {
        defer Builtins.release(args);
        restoreAllInternal();
        return .undef;
    }

    fn reset(args: []const V) V {
        defer Builtins.release(args);
        var saved = tracked;
        tracked = .empty;
        var i = saved.items.len;
        while (i > 0) {
            i -= 1;
            const mock_col = saved.items[i];
            restoreOne(mock_col.data.test_mock.?);
            mock_col.drop();
        }
        saved.deinit(allocator);
        return .undef;
    }

    fn fnThunk(frame: Frame) V {
        return fnCall(frame.args);
    }

    fn methodThunk(frame: Frame) V {
        return methodCall(frame.args);
    }

    fn resetThunk(frame: Frame) V {
        return reset(frame.args);
    }

    fn restoreAllThunk(frame: Frame) V {
        return restoreAll(frame.args);
    }

    fn makeTrackerObj() V {
        return Collection.make(false, &.{
            str("fn"),         .{ .callable = .{ .code = fnThunk, .arity = 3, .named = 0, .env = null } },
            str("method"),     .{ .callable = .{ .code = methodThunk, .arity = 4, .named = 0, .env = null } },
            str("reset"),      .{ .callable = .{ .code = resetThunk, .arity = 0, .named = 0, .env = null } },
            str("restoreAll"), .{ .callable = .{ .code = restoreAllThunk, .arity = 0, .named = 0, .env = null } },
        });
    }

    fn getProperty(m: *const TestMockObj, name: []const u8) V {
        if (eq(u8, name, "calls")) {
            if (m.calls.items.len == 0) return Collection.make(true, &.{});
            const out = allocator.alloc(V, m.calls.items.len) catch @panic("out of memory");
            defer allocator.free(out);
            for (m.calls.items, 0..) |rec, i| out[i] = rec.read();
            return Collection.make(true, out);
        }
        const methods = [_][]const u8{
            "callCount",
            "mockImplementation",
            "mockImplementationOnce",
            "resetCalls",
            "restore",
        };
        for (methods) |meth| {
            if (eq(u8, name, meth)) fail("MockFunctionContext methods require direct calls");
        }
        return .undef;
    }

    fn mockImplOnceOp(m: *TestMockObj, args: []const V) V {
        const cb = Builtins.arg(args, 0);
        if (cb != .callable) {
            return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"implementation\" argument must be of type function");
        }
        var on_call: ?usize = null;
        if (args.len >= 2 and args[1] != .undef) {
            if (args[1] != .num) {
                return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"onCall\" argument must be of type number");
            }
            const n = args[1].num;
            if (!std.math.isFinite(n) or n < 0 or @trunc(n) != n) {
                return RtHelpers.throwCodeError("RangeError", "ERR_OUT_OF_RANGE", "The value of \"onCall\" is out of range");
            }
            on_call = @intFromFloat(n);
        }
        m.once_queue.append(allocator, .{ .cb = cb.read(), .on_call = on_call }) catch @panic("out of memory");
        return .undef;
    }

    fn method(comptime name: []const u8, base: V, args: []const V) V {
        const m = base.collection.data.test_mock.?;
        if (comptime eq(u8, name, "callCount")) return Builtins.size(m.calls.items.len);
        if (comptime eq(u8, name, "mockImplementation")) {
            const cb = Builtins.arg(args, 0);
            if (cb != .callable) {
                return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"implementation\" argument must be of type function");
            }
            m.impl_fn.replace(cb.read());
            return .undef;
        }
        if (comptime eq(u8, name, "mockImplementationOnce")) return mockImplOnceOp(m, args);
        if (comptime eq(u8, name, "resetCalls")) {
            clearCalls(m);
            return .undef;
        }
        if (comptime eq(u8, name, "restore")) {
            restoreOne(m);
            return .undef;
        }
        fail("unsupported MockFunctionContext method");
    }
};
