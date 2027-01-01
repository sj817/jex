// Native node:async_hooks AsyncResource helpers (AsyncResourceOpsMod).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const AsyncHooksRuntime = _zls.AsyncHooksRuntime;
const AsyncLocalRuntime = _zls.AsyncLocalRuntime;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const CallableProps = _zls.CallableProps;
const Collection = _zls.Collection;
const CollectionOps = _zls.CollectionOps;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const RtHelpers = _zls.RtHelpers;
const V = _zls.V;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var pending: ?V = null;
// @jex-zls:end

pub const AsyncResourceOpsMod = struct {
    const max_safe_int_f64: f64 = 9_007_199_254_740_991.0;

    fn stateless(code: *const fn (Frame) V, arity: u16) V {
        return V.makeCall(.{ .code = code, .arity = arity, .named = 0, .env = null });
    }

    fn getResProto() *Collection {
        if (AsyncHooksRuntime.res_proto) |rp| return rp;
        const rp = Collection.make(false, &.{
            str("runInAsyncScope"), stateless(resRunInAsyncScopeFn, 2),
            str("bind"),            stateless(resBindFn, 2),
            str("emitDestroy"),     stateless(resEmitDestroyFn, 0),
            str("asyncId"),         stateless(resAsyncIdFn, 0),
            str("triggerAsyncId"),  stateless(resTriggerAsyncIdFn, 0),
        }).asCol();
        AsyncHooksRuntime.res_proto = rp;
        return rp;
    }

    fn validateType(v: V) ?[]const u8 {
        if (!v.isStr()) {
            _ = RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"type\" argument must be of type string",
            );
            return null;
        }
        if (v.asStr().bytes.len == 0) {
            _ = RtHelpers.throwCodeError(
                "TypeError",
                "ERR_ASYNC_TYPE",
                "Invalid name for async \"type\": empty string",
            );
            return null;
        }
        return v.asStr().bytes;
    }

    fn parseTriggerId(v: V) ?i64 {
        if (!v.isNum() or
            !std.math.isFinite(v.asNum()) or
            @trunc(v.asNum()) != v.asNum() or
            v.asNum() < -1.0 or
            v.asNum() > max_safe_int_f64)
        {
            _ = RtHelpers.throwCodeError(
                "RangeError",
                "ERR_INVALID_ASYNC_ID",
                "Invalid triggerAsyncId value",
            );
            return null;
        }
        return @intFromFloat(v.asNum());
    }

    fn parseTriggerArg(arg: V) ?i64 {
        if (arg.isUndef()) return AsyncHooksRuntime.currentExecutionAsyncId();
        if (arg.isNum()) return parseTriggerId(arg);
        if (arg.isNil()) {
            _ = RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"triggerAsyncId\" argument must be a number or options object",
            );
            return null;
        }
        if (arg.isCol() and arg.asCol().kind == .object) {
            const trig_v = CollectionOps.getBorrowed(arg, str("triggerAsyncId"));
            defer trig_v.drop();
            if (pending != null) return null;
            if (trig_v.isUndef()) return AsyncHooksRuntime.currentExecutionAsyncId();
            return parseTriggerId(trig_v);
        }
        return AsyncHooksRuntime.currentExecutionAsyncId();
    }

    fn createResource(type_str: []const u8, trigger_id: i64) V {
        const async_id = AsyncHooksRuntime.allocAsyncId();
        const snap = AsyncLocalRuntime.capture();
        AsyncHooksRuntime.registerResource(async_id, trigger_id, snap);
        const res_v = Collection.make(false, &.{
            str("\x00tag"),     str("AsyncResource"),
            str("\x00ah_id"),   num(@floatFromInt(async_id)),
            str("\x00ah_trig"), num(@floatFromInt(trigger_id)),
            str("\x00proto"),   getResProto().read(),
        });
        AsyncHooksRuntime.emitInit(async_id, type_str, trigger_id, res_v);
        if (pending != null) {
            res_v.drop();
            AsyncHooksRuntime.unregisterResource(async_id);
            return .undef;
        }
        return res_v;
    }

    fn runInScopeBorrowed(res_col: *Collection, fn_cb: Callable, this_arg: V, borrowed_args: []const V) V {
        const id_sl = res_col.lookup("\x00ah_id") orelse
            return Flow.throwError("TypeError", "Illegal invocation");
        const trig_sl = res_col.lookup("\x00ah_trig") orelse
            return Flow.throwError("TypeError", "Illegal invocation");
        const async_id: i64 = @intFromFloat(id_sl.asNum());
        const trigger_id: i64 = @intFromFloat(trig_sl.asNum());
        const snap = AsyncHooksRuntime.retainResourceSnap(async_id);
        defer AsyncLocalRuntime.dropSnap(snap);
        AsyncHooksRuntime.pushContext(async_id, trigger_id, res_col);
        defer AsyncHooksRuntime.popContext();
        const prev_als = AsyncLocalRuntime.enter(snap);

        defer AsyncLocalRuntime.restore(prev_als);
        AsyncHooksRuntime.emitBefore(async_id);
        if (pending != null) return .undef;
        const res = AsyncHooksRuntime.callBorrowedWithThis(fn_cb, this_arg, borrowed_args);
        const saved_err = pending;
        pending = null;
        AsyncHooksRuntime.emitAfter(async_id);
        if (pending != null) {
            if (saved_err) |e| e.drop();
            res.drop();
            return .undef;
        }

        if (saved_err) |e| {
            pending = e;
            res.drop();
            return .undef;
        }
        return res;
    }

    fn boundRunner(frame: Frame) V {
        defer Builtins.release(frame.args);
        const saved_this = frame.env[2];
        const effective_this = if (!saved_this.isUndef())
            saved_this
        else
            frame.receiver;
        return runInScopeBorrowed(
            frame.env[0].asCol(),
            frame.env[1].asCall(),
            effective_this,
            frame.args,
        );
    }

    fn bindResource(res_v: V, fn_v: V, this_arg: V) V {
        const bound = Callable.make(boundRunner, fn_v.asCall().arity, 0, &.{
            res_v.read(),
            fn_v.read(),
            this_arg.read(),
        });
        CallableProps.appendRaw(
            CallableProps.ensureProps(bound.asCall()),
            str("asyncResource"),
            res_v.read(),
        );
        return bound;
    }

    fn resRunInAsyncScopeFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const res_col = AsyncHooksRuntime.requireTaggedObj(frame, "AsyncResource") orelse return .undef;
        const fn_v = Builtins.arg(frame.args, 0);
        if (!fn_v.isCall()) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"fn\" argument must be of type function",
            );
        }
        const rest = if (frame.args.len > 2) frame.args[2..] else &.{};
        return runInScopeBorrowed(res_col, fn_v.asCall(), Builtins.arg(frame.args, 1), rest);
    }

    fn resBindFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        _ = AsyncHooksRuntime.requireTaggedObj(frame, "AsyncResource") orelse return .undef;
        const fn_v = Builtins.arg(frame.args, 0);
        if (!fn_v.isCall()) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"fn\" argument must be of type function",
            );
        }
        return bindResource(frame.receiver, fn_v, Builtins.arg(frame.args, 1));
    }

    fn resEmitDestroyFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const res_col = AsyncHooksRuntime.requireTaggedObj(frame, "AsyncResource") orelse return .undef;
        const id_sl = res_col.lookup("\x00ah_id") orelse return frame.receiver.read();
        const async_id: i64 = @intFromFloat(id_sl.asNum());
        if (AsyncHooksRuntime.markDestroyed(async_id)) {
            AsyncHooksRuntime.emitDestroy(async_id);
            if (pending != null) return .undef;
        }
        return frame.receiver.read();
    }

    fn resAsyncIdFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const res_col = AsyncHooksRuntime.requireTaggedObj(frame, "AsyncResource") orelse return .undef;
        const id_sl = res_col.lookup("\x00ah_id") orelse return num(-1);
        return id_sl.*;
    }

    fn resTriggerAsyncIdFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const res_col = AsyncHooksRuntime.requireTaggedObj(frame, "AsyncResource") orelse return .undef;
        const trig_sl = res_col.lookup("\x00ah_trig") orelse return num(-1);
        return trig_sl.*;
    }

    fn create(args: []const V) V {
        if (!use_arc) fail("node:async_hooks requires ARC");
        defer Builtins.release(args);
        const type_str = validateType(Builtins.arg(args, 0)) orelse return .undef;
        const trigger_id = parseTriggerArg(Builtins.arg(args, 1)) orelse return .undef;
        return createResource(type_str, trigger_id);
    }

    fn staticBind(args: []const V) V {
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
        const type_v = Builtins.arg(args, 1);
        const type_str: []const u8 = if (type_v.isUndef())
            "bound-anonymous-fn"
        else
            (validateType(type_v) orelse return .undef);
        const res_v = createResource(type_str, AsyncHooksRuntime.currentExecutionAsyncId());
        if (pending != null) {
            res_v.drop();
            return .undef;
        }
        defer res_v.drop();
        return bindResource(res_v, fn_v, Builtins.arg(args, 2));
    }

    fn initSubclass(receiver: V, args: []const V) void {
        if (!use_arc) fail("node:async_hooks requires ARC");
        defer Builtins.release(args);
        const type_str = validateType(Builtins.arg(args, 0)) orelse return;
        const trigger_id = parseTriggerArg(Builtins.arg(args, 1)) orelse return;
        const async_id = AsyncHooksRuntime.allocAsyncId();
        const snap = AsyncLocalRuntime.capture();
        AsyncHooksRuntime.registerResource(async_id, trigger_id, snap);
        CallableProps.appendRaw(receiver.asCol(), str("\x00tag"), str("AsyncResource"));
        CallableProps.appendRaw(receiver.asCol(), str("\x00ah_id"), num(@floatFromInt(async_id)));
        CallableProps.appendRaw(receiver.asCol(), str("\x00ah_trig"), num(@floatFromInt(trigger_id)));
        CallableProps.appendRaw(receiver.asCol(), str("\x00proto"), getResProto().read());
        AsyncHooksRuntime.emitInit(async_id, type_str, trigger_id, receiver);
        if (pending != null) AsyncHooksRuntime.unregisterResource(async_id);
    }
};
