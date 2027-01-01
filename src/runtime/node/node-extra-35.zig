// Stage 7 extra runtime modules: HTTP header validation,
// util.aborted/transferableAbort*, TracingChannel, and PerformanceObserver.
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
const NodeDiagChannel = _zls.NodeDiagChannel;
const PerfObserverOpsMod = _zls.PerfObserverOpsMod;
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
        return std.ascii.isAlphabetic(b) or (b >= '0' and b <= '9') or std.mem.indexOfScalar(
            u8,
            "!#$%&'*+-.^_`|~",
            b,
        ) != null;
    }

    fn validateHeaderName(args: []const V) V {
        defer Builtins.release(args);
        const name_v = Builtins.arg(args, 0);
        if (!name_v.isStr() or name_v.asStr().bytes.len == 0) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_HTTP_TOKEN",
                "Header name must be a valid HTTP token",
            );
        }
        for (name_v.asStr().bytes) |b| if (!isTokenChar(b)) return RtHelpers.throwCodeError(
            "TypeError",
            "ERR_INVALID_HTTP_TOKEN",
            "Header name must be a valid HTTP token",
        );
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
                if (i + n > s.len or (std.unicode.utf8Decode(s[i..][0..n]) catch return true) > 0xff) {
                    return true;
                }
                i += n;
            }
        }
        return false;
    }

    fn checkHeaderVal(v: V) bool {
        if (v.isStr()) return !hasInvalidHeaderChars(v.asStr().bytes);
        if (v.isCol() and v.asCol().kind == .array) {
            for (v.asCol().items) |it| if (!checkHeaderVal(it)) return false;
            return true;
        }
        if (comptime feat.url) {
            if (v.isCol() and (v.asCol().kind == .url or v.asCol().kind == .search_params)) {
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
        if (val_v.isUndef()) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_HTTP_INVALID_HEADER_VALUE",
                "Invalid value \"undefined\" for header",
            );
        }
        if (!checkHeaderVal(val_v)) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_CHAR",
                "Invalid character in header content",
            );
        }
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
            PromiseBuiltin.resolvePromise(frame.env[0].asCol(), Builtins.arg(frame.args, 0));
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
            if (!sig_v.isCol() or sig_v.asCol().kind != .abort_signal) {
                const err = Collection.make(
                    false,
                    &.{
                        str("name"),
                        str("TypeError"),
                        str("message"),
                        str("The \"signal\" argument must be an instance of AbortSignal"),
                        str("code"),
                        str("ERR_INVALID_ARG_TYPE"),
                    },
                );
                err.asCol().is_error = true;
                PromiseBuiltin.rejectPromise(p.asCol(), err);
                return p;
            }
            const sig = sig_v.asCol().data.abort_signal.?;
            if (sig.aborted) {
                PromiseBuiltin.resolvePromise(p.asCol(), .undef);
                return p;
            }
            const on_abort = Callable.make(onAbortedResolve, 1, 0, &.{p.read()});
            defer on_abort.drop();
            sig.addListener(sig_v.asCol(), "abort", on_abort, true);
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
            if (!sig_v.isCol() or sig_v.asCol().kind != .abort_signal) {
                return RtHelpers.throwCodeError(
                    "TypeError",
                    "ERR_INVALID_ARG_TYPE",
                    "The \"signal\" argument must be an instance of AbortSignal",
                );
            }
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
        if (tc_col.lookup(key)) |sl| {
            if (sl.isCol() and sl.asCol().kind == .diag_channel) {
                return sl.asCol();
            }
        }
        return null;
    }

    fn publishCh(tc_col: *Collection, key: []const u8, ctx_v: V) void {
        if (comptime !feat.als_diag) return;
        const ch = getChannel(tc_col, key) orelse return;
        NodeDiagChannel.method("publish", V.makeCol(ch), &.{ctx_v}).drop();
    }

    fn setCtxProp(ctx_v: V, key: []const u8, val: V) void {
        if (ctx_v.isCol() and ctx_v.asCol().kind == .object) {
            Collection.define(ctx_v, str(key), val);
        } else {
            val.drop();
        }
    }

    fn hasAnySub(tc_col: *Collection) bool {
        if (comptime !feat.als_diag) return false;
        for (ch_keys) |k| {
            if (getChannel(tc_col, k)) |ch| {
                if (ch.data.diag_channel.?.subscribers.items.len > 0) return true;
            }
        }
        return false;
    }

    fn hasSubscribersFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        if (!frame.receiver.isCol() or frame.receiver.asCol().kind != .object) {
            return Flow.throwError("TypeError", "Illegal invocation");
        }
        return boolean(hasAnySub(frame.receiver.asCol()));
    }

    fn subUnsubCommon(frame: Frame, comptime is_sub: bool) V {
        if (comptime !feat.als_diag) unreachable else {
            defer Builtins.release(frame.args);
            if (!frame.receiver.isCol() or frame.receiver.asCol().kind != .object) {
                return Flow.throwError("TypeError", "Illegal invocation");
            }
            const subs = Builtins.arg(frame.args, 0);
            if (!subs.isCol() or subs.asCol().kind != .object) {
                return RtHelpers.throwCodeError(
                    "TypeError",
                    "ERR_INVALID_ARG_TYPE",
                    "The \"subscribers\" argument must be of type object",
                );
            }
            const tc_col = frame.receiver.asCol();
            var all_ok = true;
            for (ch_keys) |k| {
                const sl = subs.asCol().lookup(k) orelse continue;
                if (sl.isUndef()) continue;
                const ch = getChannel(tc_col, k) orelse continue;
                if (is_sub) {
                    NodeDiagChannel.addSubscriber(ch, sl.*).drop();
                    if (pending != null) return .undef;
                } else {
                    if (!NodeDiagChannel.requireSub(sl.*)) return .undef;
                    if (!NodeDiagChannel.removeSubscriber(ch, sl.*).truth()) all_ok = false;
                }
            }
            if (is_sub) {
                return .undef;
            }
            return boolean(all_ok);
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
            if (pending == null) publishCh(frame.env[0].asCol(), "asyncStart", frame.env[1]);
            if (pending == null) publishCh(frame.env[0].asCol(), "asyncEnd", frame.env[1]);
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
            if (pending == null) publishCh(frame.env[0].asCol(), "asyncStart", frame.env[1]);
            if (pending == null) publishCh(frame.env[0].asCol(), "error", frame.env[1]);
            if (pending == null) publishCh(frame.env[0].asCol(), "asyncEnd", frame.env[1]);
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
            if (!frame.receiver.isCol() or frame.receiver.asCol().kind != .object) {
                return Flow.throwError("TypeError", "Illegal invocation");
            }
            const fn_v = Builtins.arg(frame.args, 0);
            if (!fn_v.isCall()) {
                return RtHelpers.throwCodeError(
                    "TypeError",
                    "ERR_INVALID_ARG_TYPE",
                    "The \"fn\" argument must be of type function",
                );
            }
            const tc_col = frame.receiver.asCol();
            const rest = if (frame.args.len > 3) frame.args[3..] else &.{};
            if (!hasAnySub(tc_col)) {
                return callWithThis(fn_v.asCall(), Builtins.arg(frame.args, 2), rest);
            }
            const ctx_arg = Builtins.arg(frame.args, 1);
            const ctx_v = if_blk_1: {
                if (ctx_arg.isUndef()) {
                    break :if_blk_1 Collection.make(false, &.{});
                }
                break :if_blk_1 ctx_arg.read();
            };
            defer ctx_v.drop();
            publishCh(tc_col, "start", ctx_v);
            if (pending != null) return .undef;
            const res = callWithThis(fn_v.asCall(), Builtins.arg(frame.args, 2), rest);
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
            if (arg0.isStr()) {
                for (ch_keys, 0..) |k, i| {
                    const nm = std.mem.concat(
                        allocator,
                        u8,
                        &.{ "tracing:", arg0.asStr().bytes, ":", k },
                    ) catch @panic("out of memory");
                    chs[i] = NodeDiagChannel.channel(&.{String.adopt(nm)});
                }
            } else if (arg0.isCol() and arg0.asCol().kind == .object) {
                for (ch_keys, 0..) |k, i| {
                    const sl = arg0.asCol().lookup(k) orelse continue;
                    if (sl.isCol() and sl.asCol().kind == .diag_channel) chs[i] = sl.read();
                }
            } else return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"nameOrChannels\" argument must be of type string or an object",
            );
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

pub const PerfObserverOps = PerfObserverOpsMod;
