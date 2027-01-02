// Node-API (N-API v8) errors, promises, async_work, threadsafe_function, and cleanup hooks.
// @jex-rt:begin
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const Builtins = _zls.Builtins;
const CallStack = _zls.CallStack;
const Collection = _zls.Collection;
const EventLoop = _zls.EventLoop;
const Flow = _zls.Flow;
const NodeNapi = _zls.NodeNapi;
const PromiseBuiltin = _zls.PromiseBuiltin;
const RtHelpers = _zls.RtHelpers;
const V = _zls.V;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var global_io: std.Io = undefined;
var pending: ?V = null;
// @jex-zls:end

pub const NapiAsync = struct {
    const N = NodeNapi;
    const Env = ?N.NapiEnv;
    const Val = ?N.NapiValue;
    const St = N.NapiStatus;

    const AsyncExecFn = *const fn (Env, ?*anyopaque) callconv(.c) void;
    const AsyncCompleteFn = *const fn (Env, St, ?*anyopaque) callconv(.c) void;
    const CleanupHookFn = *const fn (?*anyopaque) callconv(.c) void;
    const TsfnCallJsFn = *const fn (Env, Val, ?*anyopaque, ?*anyopaque) callconv(.c) void;

    const CleanupHook = struct { fun: CleanupHookFn, arg: ?*anyopaque };
    const Deferred = struct { promise: *Collection };
    const WorkItem = struct {
        exec: AsyncExecFn,
        complete: ?AsyncCompleteFn,
        data: ?*anyopaque,
        cancelled: bool = false,
        queued: bool = false,
    };

    const TsfnState = struct {
        func: V,
        context: ?*anyopaque,
        call_js: ?TsfnCallJsFn,
        fin: ?N.NapiFinalize,
        fin_data: ?*anyopaque,
        ref_count: usize,
        closing: bool = false,
    };

    var work_mutex: std.Io.Mutex = .init;
    var done_works: std.ArrayList(*WorkItem) = .empty;
    var cleanup_hooks: std.ArrayList(CleanupHook) = .empty;
    var uv_loop_sentinel: u8 = 0;

    fn makeNamedErrObj(err_name: []const u8, code: ?[]const u8, msg: []const u8) V {
        const err = if (code != null and code.?.len > 0)
            Collection.make(false, &.{
                str("name"),
                str(err_name),
                str("message"),
                RtHelpers.makeStr(msg),
                str("code"),
                RtHelpers.makeStr(code.?),
            })
        else
            Collection.make(false, &.{ str("name"), str(err_name), str("message"), RtHelpers.makeStr(msg) });
        err.asCol().is_error = true;
        CallStack.attach(err.asCol());
        return err;
    }

    fn createNamedErr(err_name: []const u8, env: Env, code: Val, msg: Val, out: ?*Val) St {
        const msg_v = N.reqVal(env, msg, out != null) orelse return .invalid_arg;
        if (!msg_v.isStr()) return .string_expected;
        const code_s: ?[]const u8 = if (code) |cv| blk: {
            const cval = N.getVal(cv) orelse return .invalid_arg;
            if (!cval.isStr()) return .string_expected;
            break :blk cval.asStr().bytes;
        } else null;
        return N.outVal(env, out, makeNamedErrObj(err_name, code_s, msg_v.asStr().bytes));
    }

    fn throwNamedC(err_name: []const u8, env: Env, code: ?[*:0]const u8, msg: ?[*:0]const u8) St {
        if (env == null or msg == null) return .invalid_arg;
        if (pending != null) return .pending_exception;
        pending = makeNamedErrObj(
            err_name,
            if (code) |c| std.mem.span(c) else null,
            std.mem.span(msg.?),
        );
        return .ok;
    }

    fn drainCompletedWork() void {
        const env: Env = @ptrCast(&N.env_sentinel);
        while (true) {
            work_mutex.lockUncancelable(global_io);
            const maybe: ?*WorkItem = mb: {
                if (done_works.items.len > 0) break :mb done_works.orderedRemove(0);
                break :mb null;
            };
            work_mutex.unlock(global_io);
            const w = maybe orelse break;
            if (w.complete) |cb| {
                cb(env, if (w.cancelled) .cancelled else .ok, w.data);
            }
        }
    }

    fn cleanup() void {
        drainCompletedWork();
        done_works.deinit(allocator);
        done_works = .empty;
        var i = cleanup_hooks.items.len;
        while (i > 0) : (i -= 1) {
            const h = cleanup_hooks.items[i - 1];
            h.fun(h.arg);
        }
        cleanup_hooks.deinit(allocator);
        cleanup_hooks = .empty;
    }

    pub export fn napi_create_error(env: Env, code: Val, msg: Val, out: ?*Val) callconv(.c) St {
        return createNamedErr("Error", env, code, msg, out);
    }

    pub export fn napi_create_type_error(env: Env, code: Val, msg: Val, out: ?*Val) callconv(.c) St {
        return createNamedErr("TypeError", env, code, msg, out);
    }

    pub export fn napi_create_range_error(env: Env, code: Val, msg: Val, out: ?*Val) callconv(.c) St {
        return createNamedErr("RangeError", env, code, msg, out);
    }

    pub export fn napi_is_error(env: Env, value: Val, out: ?*bool) callconv(.c) St {
        const v = N.reqVal(env, value, out != null) orelse return .invalid_arg;
        return N.setOut(bool, env, out, v.isCol() and v.asCol().is_error);
    }

    pub export fn napi_throw(env: Env, err_val: Val) callconv(.c) St {
        const v = N.reqVal(env, err_val, true) orelse return .invalid_arg;
        if (pending != null) return .pending_exception;
        pending = v.read();
        return .ok;
    }

    pub export fn napi_throw_error(env: Env, code: ?[*:0]const u8, msg: ?[*:0]const u8) callconv(.c) St {
        return throwNamedC("Error", env, code, msg);
    }

    pub export fn napi_throw_type_error(
        env: Env,
        code: ?[*:0]const u8,
        msg: ?[*:0]const u8,
    ) callconv(.c) St {
        return throwNamedC("TypeError", env, code, msg);
    }

    pub export fn napi_throw_range_error(
        env: Env,
        code: ?[*:0]const u8,
        msg: ?[*:0]const u8,
    ) callconv(.c) St {
        return throwNamedC("RangeError", env, code, msg);
    }

    pub export fn napi_is_exception_pending(env: Env, out: ?*bool) callconv(.c) St {
        return N.setOut(bool, env, out, pending != null);
    }

    pub export fn napi_get_and_clear_last_exception(env: Env, out: ?*Val) callconv(.c) St {
        if (env == null or out == null) return .invalid_arg;
        return N.outVal(env, out, if (pending != null) Flow.caught() else .undef);
    }

    pub export fn napi_get_last_error_info(
        env: Env,
        out: ?*?*const N.NapiExtendedErrorInfo,
    ) callconv(.c) St {
        return N.setOut(?*const N.NapiExtendedErrorInfo, env, out, &N.last_error);
    }

    pub export fn napi_fatal_error(
        location: ?[*]const u8,
        loc_len: usize,
        message: ?[*]const u8,
        msg_len: usize,
    ) callconv(.c) noreturn {
        _ = .{ location, loc_len, message, msg_len };
        @panic("napi_fatal_error");
    }

    pub export fn napi_fatal_exception(env: Env, err_val: Val) callconv(.c) St {
        return napi_throw(env, err_val);
    }

    pub export fn napi_create_promise(env: Env, deferred_out: ?*?N.NapiDeferred, out: ?*Val) callconv(.c) St {
        if (env == null or deferred_out == null or out == null) return .invalid_arg;
        if (comptime !feat.async_rt) return .generic_failure;
        const p = PromiseBuiltin.makePromise();
        const def = allocator.create(Deferred) catch @panic("out of memory");
        def.* = .{ .promise = p.read().asCol() };
        deferred_out.?.* = @ptrCast(def);
        return N.outVal(env, out, p);
    }

    pub export fn napi_resolve_deferred(env: Env, deferred_h: ?N.NapiDeferred, res: Val) callconv(.c) St {
        if (env == null or deferred_h == null) return .invalid_arg;
        const v = N.getVal(res) orelse return .invalid_arg;
        const def: *Deferred = @ptrCast(@alignCast(deferred_h.?));
        if (comptime feat.async_rt) {
            PromiseBuiltin.resolvePromise(def.promise, v.read());
        }
        def.promise.drop();
        allocator.destroy(def);
        return .ok;
    }

    pub export fn napi_reject_deferred(env: Env, deferred_h: ?N.NapiDeferred, reason: Val) callconv(.c) St {
        if (env == null or deferred_h == null) return .invalid_arg;
        const v = N.getVal(reason) orelse return .invalid_arg;
        const def: *Deferred = @ptrCast(@alignCast(deferred_h.?));
        if (comptime feat.async_rt) {
            PromiseBuiltin.rejectPromise(def.promise, v.read());
        }
        def.promise.drop();
        allocator.destroy(def);
        return .ok;
    }

    pub export fn napi_is_promise(env: Env, value: Val, out: ?*bool) callconv(.c) St {
        const v = N.reqVal(env, value, out != null) orelse return .invalid_arg;
        return N.setOut(bool, env, out, v.isCol() and v.asCol().kind == .promise);
    }

    fn runWorkThread(w: *WorkItem) void {
        if (!w.cancelled) {
            w.exec(@ptrCast(&N.env_sentinel), w.data);
        }
        work_mutex.lockUncancelable(global_io);
        done_works.append(allocator, w) catch {};
        work_mutex.unlock(global_io);
        if (comptime feat.async_rt) {
            EventLoop.wake();
        }
    }

    pub export fn napi_create_async_work(
        env: Env,
        _: Val,
        _: Val,
        exec: ?AsyncExecFn,
        complete: ?AsyncCompleteFn,
        data: ?*anyopaque,
        out: ?*?N.NapiAsyncWork,
    ) callconv(.c) St {
        if (env == null or exec == null or out == null) return .invalid_arg;
        const w = allocator.create(WorkItem) catch @panic("out of memory");
        w.* = .{ .exec = exec.?, .complete = complete, .data = data };
        out.?.* = @ptrCast(w);
        return .ok;
    }

    pub export fn napi_delete_async_work(env: Env, work_h: ?N.NapiAsyncWork) callconv(.c) St {
        if (env == null or work_h == null) return .invalid_arg;
        const w: *WorkItem = @ptrCast(@alignCast(work_h.?));
        allocator.destroy(w);
        return .ok;
    }

    pub export fn napi_queue_async_work(env: Env, work_h: ?N.NapiAsyncWork) callconv(.c) St {
        if (env == null or work_h == null) return .invalid_arg;
        const w: *WorkItem = @ptrCast(@alignCast(work_h.?));
        w.queued = true;
        if (std.Thread.spawn(.{}, runWorkThread, .{w})) |t| {
            t.detach();
            return .ok;
        } else |_| {
            if (!w.cancelled) w.exec(env, w.data);
            if (w.complete) |cb| {
                const st: St = if (w.cancelled) .cancelled else .ok;
                cb(env, st, w.data);
            }
            return .ok;
        }
    }

    pub export fn napi_cancel_async_work(env: Env, work_h: ?N.NapiAsyncWork) callconv(.c) St {
        if (env == null or work_h == null) return .invalid_arg;
        const w: *WorkItem = @ptrCast(@alignCast(work_h.?));
        if (!w.queued) return .generic_failure;
        w.cancelled = true;
        return .ok;
    }

    pub export fn napi_create_threadsafe_function(
        env: Env,
        func: Val,
        _: Val,
        _: Val,
        _: usize,
        initial_threads: usize,
        fin_data: ?*anyopaque,
        fin: ?N.NapiFinalize,
        context: ?*anyopaque,
        call_js: ?TsfnCallJsFn,
        out: ?*?N.NapiThreadsafeFunction,
    ) callconv(.c) St {
        if (env == null or out == null or initial_threads == 0) return .invalid_arg;
        const fv: V = fvb: {
            if (func) |fh| break :fvb (N.getVal(fh) orelse return .invalid_arg).read();
            break :fvb .undef;
        };
        const tsfn = allocator.create(TsfnState) catch @panic("out of memory");
        tsfn.* = .{
            .func = fv,
            .context = context,
            .call_js = call_js,
            .fin = fin,
            .fin_data = fin_data,
            .ref_count = initial_threads,
        };
        out.?.* = @ptrCast(tsfn);
        return .ok;
    }

    pub export fn napi_get_threadsafe_function_context(
        tsfn_h: ?N.NapiThreadsafeFunction,
        out: ?*?*anyopaque,
    ) callconv(.c) St {
        if (tsfn_h == null or out == null) return .invalid_arg;
        const tsfn: *TsfnState = @ptrCast(@alignCast(tsfn_h.?));
        out.?.* = tsfn.context;
        return .ok;
    }

    pub export fn napi_acquire_threadsafe_function(tsfn_h: ?N.NapiThreadsafeFunction) callconv(.c) St {
        if (tsfn_h == null) return .invalid_arg;
        const tsfn: *TsfnState = @ptrCast(@alignCast(tsfn_h.?));
        if (tsfn.closing) return .closing;
        tsfn.ref_count += 1;
        return .ok;
    }

    pub export fn napi_release_threadsafe_function(
        tsfn_h: ?N.NapiThreadsafeFunction,
        _: c_int,
    ) callconv(.c) St {
        if (tsfn_h == null) return .invalid_arg;
        const tsfn: *TsfnState = @ptrCast(@alignCast(tsfn_h.?));
        if (tsfn.ref_count > 0) tsfn.ref_count -= 1;
        if (tsfn.ref_count == 0) {
            tsfn.closing = true;
            if (tsfn.fin) |f| f(@ptrCast(&N.env_sentinel), tsfn.fin_data, tsfn.context);
            tsfn.func.drop();
            allocator.destroy(tsfn);
        }
        return .ok;
    }

    pub export fn napi_call_threadsafe_function(
        tsfn_h: ?N.NapiThreadsafeFunction,
        data: ?*anyopaque,
        _: c_int,
    ) callconv(.c) St {
        if (tsfn_h == null) return .invalid_arg;
        const tsfn: *TsfnState = @ptrCast(@alignCast(tsfn_h.?));
        if (tsfn.closing) return .closing;
        const env: Env = @ptrCast(&N.env_sentinel);
        const fn_h: Val = fhb: {
            if (tsfn.func.isCall()) break :fhb N.makeHandle(tsfn.func.read());
            break :fhb null;
        };
        if (tsfn.call_js) |cb| {
            cb(env, fn_h, tsfn.context, data);
        } else if (tsfn.func.isCall()) {
            const res = tsfn.func.asCall().callWithReceiver(.undef, &.{});
            res.drop();
        }
        return .ok;
    }

    pub export fn napi_ref_threadsafe_function(env: Env, tsfn_h: ?N.NapiThreadsafeFunction) callconv(.c) St {
        if (env == null or tsfn_h == null) return .invalid_arg;
        return .ok;
    }

    pub export fn napi_unref_threadsafe_function(
        env: Env,
        tsfn_h: ?N.NapiThreadsafeFunction,
    ) callconv(.c) St {
        if (env == null or tsfn_h == null) return .invalid_arg;
        return .ok;
    }

    pub export fn napi_add_env_cleanup_hook(
        env: Env,
        fun: ?CleanupHookFn,
        arg: ?*anyopaque,
    ) callconv(.c) St {
        if (env == null or fun == null) return .invalid_arg;
        cleanup_hooks.append(allocator, .{ .fun = fun.?, .arg = arg }) catch @panic("out of memory");
        return .ok;
    }

    pub export fn napi_remove_env_cleanup_hook(
        env: Env,
        fun: ?CleanupHookFn,
        arg: ?*anyopaque,
    ) callconv(.c) St {
        if (env == null or fun == null) return .invalid_arg;
        var i: usize = cleanup_hooks.items.len;
        while (i > 0) : (i -= 1) {
            const h = cleanup_hooks.items[i - 1];
            if (h.fun == fun.? and h.arg == arg) {
                _ = cleanup_hooks.orderedRemove(i - 1);
                return .ok;
            }
        }
        return .invalid_arg;
    }

    pub export fn napi_get_uv_event_loop(env: Env, out: ?*?*anyopaque) callconv(.c) St {
        return N.setOut(?*anyopaque, env, out, @ptrCast(&uv_loop_sentinel));
    }

    pub export fn napi_async_init(env: Env, _: Val, _: Val, out: ?*?N.NapiAsyncContext) callconv(.c) St {
        return N.setOut(?N.NapiAsyncContext, env, out, @ptrFromInt(1));
    }

    pub export fn napi_async_destroy(env: Env, ctx: ?N.NapiAsyncContext) callconv(.c) St {
        if (env == null or ctx == null) return .invalid_arg;
        return .ok;
    }

    pub export fn napi_make_callback(
        env: Env,
        _: ?N.NapiAsyncContext,
        recv: Val,
        func: Val,
        argc: usize,
        argv_ptr: ?[*]const Val,
        result: ?*Val,
    ) callconv(.c) St {
        const fn_v = N.reqVal(env, func, argc == 0 or argv_ptr != null) orelse return .invalid_arg;
        if (!fn_v.isCall()) return .function_expected;
        const recv_v: V = rvb: {
            if (recv) |r| break :rvb N.getVal(r) orelse return .invalid_arg;
            break :rvb .undef;
        };
        const call_args = allocator.alloc(V, argc) catch @panic("out of memory");
        defer allocator.free(call_args);
        for (0..argc) |i| {
            const av = N.getVal(argv_ptr.?[i]) orelse {
                Builtins.release(call_args[0..i]);
                return .invalid_arg;
            };
            call_args[i] = av.read();
        }
        const res = fn_v.asCall().callWithReceiver(recv_v, call_args);
        if (pending != null) {
            res.drop();
            return .pending_exception;
        }
        if (result) |r| r.* = N.makeHandle(res) else res.drop();
        return .ok;
    }
};
// @jex-rt:end
