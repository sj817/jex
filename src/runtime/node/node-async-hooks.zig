// Native node:async_hooks execution context tracking, createHook, and AsyncResource runtime.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const AsyncCtxSnapshot = _zls.AsyncCtxSnapshot;
const AsyncLocalRuntime = _zls.AsyncLocalRuntime;
const AsyncResourceOpsMod = _zls.AsyncResourceOpsMod;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const CollectionOps = _zls.CollectionOps;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const Pack = _zls.Pack;
const RtHelpers = _zls.RtHelpers;
const V = _zls.V;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end

pub const AsyncHooksRuntime = struct {
    const eq = std.mem.eql;

    const CtxFrame = struct {
        async_id: i64,
        trigger_async_id: i64,
        resource: ?*Collection,
    };

    const HookRecord = struct {
        id: u64,
        enabled: bool = false,
        init_cb: ?V = null,
        before_cb: ?V = null,
        after_cb: ?V = null,
        destroy_cb: ?V = null,
        promise_resolve_cb: ?V = null,

        fn deinit(self: *HookRecord) void {
            if (self.init_cb) |v| v.drop();
            if (self.before_cb) |v| v.drop();
            if (self.after_cb) |v| v.drop();
            if (self.destroy_cb) |v| v.drop();
            if (self.promise_resolve_cb) |v| v.drop();
            self.* = .{ .id = self.id };
        }
    };

    const ResourceState = struct {
        trigger_async_id: i64,
        als_snap: ?*AsyncCtxSnapshot = null,
        destroyed: bool = false,
    };

    var next_async_id: i64 = 2;
    var next_hook_id: u64 = 1;
    var active_count: usize = 0;
    var in_hook: bool = false;
    var ctx_stack: std.ArrayList(CtxFrame) = .empty;
    var hooks: std.ArrayList(HookRecord) = .empty;
    var resources: std.AutoHashMapUnmanaged(i64, ResourceState) = .empty;
    var root_resource: ?*Collection = null;
    var hook_proto: ?*Collection = null;
    var res_proto: ?*Collection = null;

    fn dropOptCol(slot: *?*Collection) void {
        if (slot.*) |col| {
            slot.* = null;
            col.drop();
        }
    }

    fn cleanup() void {
        var saved_ctx = ctx_stack;
        ctx_stack = .empty;
        for (saved_ctx.items) |frame| if (frame.resource) |r| r.drop();
        saved_ctx.deinit(allocator);
        var saved_hooks = hooks;
        hooks = .empty;
        for (saved_hooks.items) |*h| h.deinit();
        saved_hooks.deinit(allocator);
        var saved_res = resources;
        resources = .empty;
        var it = saved_res.valueIterator();
        while (it.next()) |st| AsyncLocalRuntime.dropSnap(st.als_snap);
        saved_res.deinit(allocator);
        dropOptCol(&root_resource);
        dropOptCol(&hook_proto);
        dropOptCol(&res_proto);
        next_async_id = 2;
        next_hook_id = 1;
        active_count = 0;
        in_hook = false;
    }

    fn allocAsyncId() i64 {
        const id = next_async_id;
        next_async_id += 1;
        return id;
    }

    fn currentExecutionAsyncId() i64 {
        const len = ctx_stack.items.len;
        if (len == 0) return 1;
        return ctx_stack.items[len - 1].async_id;
    }

    fn currentTriggerAsyncId() i64 {
        const len = ctx_stack.items.len;
        if (len == 0) return 0;
        return ctx_stack.items[len - 1].trigger_async_id;
    }

    fn getRootResource() V {
        if (root_resource == null) root_resource = Collection.make(false, &.{}).asCol();
        return root_resource.?.read();
    }

    fn pushContext(async_id: i64, trigger_async_id: i64, res_col: ?*Collection) void {
        const owned_res = if (res_col) |r| r.read().asCol() else null;
        ctx_stack.append(allocator, .{
            .async_id = async_id,
            .trigger_async_id = trigger_async_id,
            .resource = owned_res,
        }) catch @panic("out of memory");
    }

    fn popContext() void {
        if (ctx_stack.pop()) |frame| {
            if (frame.resource) |r| {
                r.drop();
            }
        }
    }

    fn registerResource(async_id: i64, trigger_id: i64, snap: ?*AsyncCtxSnapshot) void {
        resources.put(allocator, async_id, .{
            .trigger_async_id = trigger_id,
            .als_snap = snap,
            .destroyed = false,
        }) catch @panic("out of memory");
    }

    fn unregisterResource(async_id: i64) void {
        if (resources.fetchRemove(async_id)) |kv| {
            AsyncLocalRuntime.dropSnap(kv.value.als_snap);
        }
    }

    fn retainResourceSnap(async_id: i64) ?*AsyncCtxSnapshot {
        const st = resources.getPtr(async_id) orelse return null;
        if (st.als_snap) |s| return s.retain();
        return null;
    }

    fn markDestroyed(async_id: i64) bool {
        const st = resources.getPtr(async_id) orelse return false;
        if (st.destroyed) return false;
        st.destroyed = true;
        AsyncLocalRuntime.dropSnap(st.als_snap);
        st.als_snap = null;
        return true;
    }

    fn hasActiveHooks() bool {
        return active_count > 0 and !in_hook;
    }

    fn callBorrowedWithThis(cb: Callable, receiver: V, borrowed: []const V) V {
        if (borrowed.len <= 16) {
            var buf: [16]V = undefined;
            for (borrowed, 0..) |v, i| buf[i] = v.read();
            return cb.callWithReceiver(receiver, buf[0..borrowed.len]);
        }
        const buf = allocator.alloc(V, borrowed.len) catch @panic("out of memory");
        defer allocator.free(buf);
        for (borrowed, 0..) |v, i| buf[i] = v.read();
        return cb.callWithReceiver(receiver, buf);
    }

    fn dispatchHook(comptime field: []const u8, borrowed_args: []const V) void {
        if (!hasActiveHooks()) return;
        var count: usize = 0;
        for (hooks.items) |*h| if (@field(h, field) != null) {
            count += 1;
        };
        if (count == 0) return;
        var stack_buf: [16]V = undefined;
        const heap_buf: ?[]V = if (count > 16)
            allocator.alloc(V, count) catch @panic("out of memory")
        else
            null;
        defer if (heap_buf) |hb| allocator.free(hb);
        const snap: []V = if (heap_buf) |hb| hb else stack_buf[0..count];
        var idx: usize = 0;
        for (hooks.items) |*h| if (@field(h, field)) |cb| {
            snap[idx] = cb.read();
            idx += 1;
        };
        defer Builtins.release(snap);
        const prev_in = in_hook;
        in_hook = true;
        defer in_hook = prev_in;
        for (snap) |cb| {
            if (pending != null) break;
            callBorrowedWithThis(cb.asCall(), .undef, borrowed_args).drop();
        }
    }

    fn emitInit(async_id: i64, type_str: []const u8, trigger_id: i64, resource: V) void {
        if (!hasActiveHooks()) return;
        const type_v = RtHelpers.makeStr(type_str);
        defer type_v.drop();
        dispatchHook("init_cb", &.{
            num(@floatFromInt(async_id)),
            type_v,
            num(@floatFromInt(trigger_id)),
            resource,
        });
    }

    fn emitBefore(async_id: i64) void {
        if (!hasActiveHooks()) return;
        dispatchHook("before_cb", &.{num(@floatFromInt(async_id))});
    }

    fn emitAfter(async_id: i64) void {
        if (!hasActiveHooks()) return;
        dispatchHook("after_cb", &.{num(@floatFromInt(async_id))});
    }

    fn emitDestroy(async_id: i64) void {
        if (!hasActiveHooks()) return;
        dispatchHook("destroy_cb", &.{num(@floatFromInt(async_id))});
    }

    fn emitPromiseResolve(async_id: i64) void {
        if (!hasActiveHooks()) return;
        dispatchHook("promise_resolve_cb", &.{num(@floatFromInt(async_id))});
    }

    fn executionAsyncId(args: []const V) V {
        defer Builtins.release(args);
        return num(@floatFromInt(currentExecutionAsyncId()));
    }

    fn triggerAsyncId(args: []const V) V {
        defer Builtins.release(args);
        return num(@floatFromInt(currentTriggerAsyncId()));
    }

    fn executionAsyncResource(args: []const V) V {
        defer Builtins.release(args);
        const len = ctx_stack.items.len;
        if (len > 0) {
            if (ctx_stack.items[len - 1].resource) |r| {
                return r.read();
            }
        }
        return getRootResource();
    }

    fn requireTaggedObj(frame: Frame, expected_tag: []const u8) ?*Collection {
        if (frame.receiver.isCol() and frame.receiver.asCol().kind == .object) {
            const c = frame.receiver.asCol();
            if (c.lookup("\x00tag")) |t| {
                if (t.isStr() and eq(u8, t.asStr().bytes, expected_tag)) {
                    return c;
                }
            }
        }
        _ = Flow.throwError("TypeError", "Illegal invocation");
        return null;
    }
    const cb_specs = .{
        .{ "init", "init_cb", "\x00ah_init" },
        .{ "before", "before_cb", "\x00ah_before" },
        .{ "after", "after_cb", "\x00ah_after" },
        .{ "destroy", "destroy_cb", "\x00ah_destroy" },
        .{ "promiseResolve", "promise_resolve_cb", "\x00ah_pres" },
    };

    fn findHookIdx(id: u64) ?usize {
        for (hooks.items, 0..) |*h, i| if (h.id == id) return i;
        return null;
    }

    fn hookEnableFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const c = requireTaggedObj(frame, "AsyncHook") orelse return .undef;
        const id_sl = c.lookup("\x00ah_hook_id") orelse return frame.receiver.read();
        if (!id_sl.isNum()) return frame.receiver.read();
        const id: u64 = @intFromFloat(id_sl.asNum());
        if (findHookIdx(id) == null) {
            var rec = HookRecord{ .id = id, .enabled = true };
            inline for (cb_specs) |spec| {
                if (c.lookup(spec[2])) |sl| {
                    if (sl.isCall()) {
                        @field(rec, spec[1]) = sl.read();
                    }
                }
            }
            hooks.append(allocator, rec) catch @panic("out of memory");
            active_count += 1;
        }
        return frame.receiver.read();
    }

    fn hookDisableFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const c = requireTaggedObj(frame, "AsyncHook") orelse return .undef;
        const id_sl = c.lookup("\x00ah_hook_id") orelse return frame.receiver.read();
        if (!id_sl.isNum()) return frame.receiver.read();
        const id: u64 = @intFromFloat(id_sl.asNum());
        if (findHookIdx(id)) |idx| {
            var old = hooks.orderedRemove(idx);
            old.deinit();
            active_count -= 1;
        }
        return frame.receiver.read();
    }

    fn getHookProto() *Collection {
        if (hook_proto) |hp| return hp;
        const hp = Collection.make(false, &.{
            str("enable"),  V.makeCall(.{ .code = hookEnableFn, .arity = 0, .named = 0, .env = null }),
            str("disable"), V.makeCall(.{ .code = hookDisableFn, .arity = 0, .named = 0, .env = null }),
        }).asCol();
        hook_proto = hp;
        return hp;
    }

    fn createHook(args: []const V) V {
        if (!use_arc) fail("node:async_hooks requires ARC");
        defer Builtins.release(args);
        const cbs = Builtins.arg(args, 0);
        if (!cbs.isCol() or cbs.asCol().kind != .object) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"callbacks\" argument must be of type object",
            );
        }
        const id = next_hook_id;
        var pack: Pack = .{};

        defer pack.free();
        pack.field(str("\x00tag"), str("AsyncHook"));
        pack.field(str("\x00ah_hook_id"), num(@floatFromInt(id)));
        pack.field(str("\x00proto"), getHookProto().read());
        inline for (cb_specs) |spec| {
            const val = CollectionOps.getBorrowed(cbs, str(spec[0]));
            if (pending != null) {
                val.drop();
                Builtins.release(pack.values.items);
                return .undef;
            }
            if (!val.isUndef()) {
                if (!val.isCall()) {
                    val.drop();
                    Builtins.release(pack.values.items);
                    return RtHelpers.throwCodeError(
                        "TypeError",
                        "ERR_ASYNC_CALLBACK",
                        "hook." ++ spec[0] ++ " must be a function",
                    );
                }
                pack.field(str(spec[2]), val);
            }
        }
        next_hook_id += 1;

        return Collection.make(false, pack.values.items);
    }

    const provider_list =
        "NONE DIRHANDLE DNSCHANNEL ELDHISTOGRAM FILEHANDLE FILEHANDLECLOSEREQ BLOBREADER FSEVENTWRAP " ++
        "FSREQCALLBACK FSREQPROMISE GETADDRINFOREQWRAP GETNAMEINFOREQWRAP HEAPSNAPSHOT HTTP2SESSION " ++
        "HTTP2STREAM HTTP2PING HTTP2SETTINGS HTTPINCOMINGMESSAGE HTTPCLIENTREQUEST LOCKS JSSTREAM " ++
        "JSUDPWRAP MESSAGEPORT PIPECONNECTWRAP PIPESERVERWRAP PIPEWRAP PROCESSWRAP PROMISE QUERYWRAP " ++
        "QUIC_ENDPOINT QUIC_LOGSTREAM QUIC_SESSION QUIC_STREAM QUIC_UDP SHUTDOWNWRAP SIGNALWRAP " ++
        "STATWATCHER STREAMPIPE TCPCONNECTWRAP TCPSERVERWRAP TCPWRAP TTYWRAP UDPSENDWRAP UDPWRAP " ++
        "SIGINTWATCHDOG WORKER WORKERCPUPROFILE WORKERCPUUSAGE WORKERHEAPPROFILE WORKERHEAPSNAPSHOT " ++
        "WORKERHEAPSTATISTICS WRITEWRAP ZLIB CHECKPRIMEREQUEST PBKDF2REQUEST KEYPAIRGENREQUEST " ++
        "KEYGENREQUEST KEYEXPORTREQUEST ARGON2REQUEST CIPHERREQUEST DERIVEBITSREQUEST HASHREQUEST " ++
        "RANDOMBYTESREQUEST RANDOMPRIMEREQUEST SCRYPTREQUEST SIGNREQUEST TLSWRAP VERIFYREQUEST";

    fn asyncWrapProviders(args: []const V) V {
        defer Builtins.release(args);
        var pack: Pack = .{};
        defer pack.free();
        pack.field(str("\x00proto"), .nil);
        var it = std.mem.splitScalar(u8, provider_list, ' ');
        var idx: usize = 0;
        while (it.next()) |nm| : (idx += 1) pack.field(str(nm), num(@floatFromInt(idx)));
        return Collection.make(false, pack.values.items);
    }
};

pub const AsyncResourceOps = AsyncResourceOpsMod;
