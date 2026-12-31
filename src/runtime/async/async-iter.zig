// Native for-await-of async iterable adapters for async generators, streams, readline, fs.Dir, and sync fallback.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const AsyncFrame = _zls.AsyncFrame;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const FsDirObj = _zls.FsDirObj;
const GeneratorOps = _zls.GeneratorOps;
const Iterator = _zls.Iterator;
const NodeReadline = _zls.NodeReadline;
const NodeStream = _zls.NodeStream;
const NumberBuiltin = _zls.NumberBuiltin;
const Pack = _zls.Pack;
const PromiseBuiltin = _zls.PromiseBuiltin;
const StreamRuntime = _zls.StreamRuntime;
const SymbolRuntime = _zls.SymbolRuntime;
const V = _zls.V;
const WebStreams = _zls.WebStreams;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var pending: ?V = null;
// @jex-zls:end
pub const AsyncIterOps = struct {
    fn resolvedResult(val: V, done: bool) V {
        const p = Collection.makePromise();
        PromiseBuiltin.resolvePromise(p.asCol(), GeneratorOps.makeIterResult(val, done));
        return p;
    }

    fn rejectedPromise(err: V) V {
        const p = Collection.makePromise();
        PromiseBuiltin.rejectPromise(p.asCol(), err);
        return p;
    }

    fn pushQueueData(frame: Frame) V {
        defer Builtins.release(frame.args);
        const st = frame.env[0].asCol(); // [chunks_arr, waiters_arr, ended_bool, err_v, has_err]
        if (st.items[2].asBool()) return .undef;
        const chunk = Builtins.arg(frame.args, 0).read();
        const waiters = st.items[1].asCol();
        if (waiters.items.len > 0) {
            const p_v = waiters.items[0];
            std.mem.copyForwards(V, waiters.items[0 .. waiters.items.len - 1], waiters.items[1..]);
            waiters.resizeItems(waiters.items.len - 1);
            defer p_v.drop();
            PromiseBuiltin.resolvePromise(p_v.asCol(), GeneratorOps.makeIterResult(chunk, false));
            return .undef;
        }
        const chunks = st.items[0].asCol();
        chunks.pushItem(chunk);
        return .undef;
    }

    fn pushQueueEnd(frame: Frame) V {
        defer Builtins.release(frame.args);
        const st = frame.env[0].asCol();
        if (st.items[2].asBool()) return .undef;
        st.items[2] = boolean(true);
        const waiters = st.items[1].asCol();
        var i: usize = 0;
        while (i < waiters.items.len) : (i += 1) {
            PromiseBuiltin.resolvePromise(waiters.items[i].asCol(), GeneratorOps.makeIterResult(.undef, true));
            waiters.items[i].drop();
        }
        waiters.freeItems();
        return .undef;
    }

    fn pushQueueErr(frame: Frame) V {
        defer Builtins.release(frame.args);
        const st = frame.env[0].asCol();
        if (st.items[2].asBool()) return .undef;
        st.items[2] = boolean(true);
        const err = Builtins.arg(frame.args, 0).read();
        const waiters = st.items[1].asCol();
        if (waiters.items.len > 0) {
            var i: usize = 0;
            while (i < waiters.items.len) : (i += 1) {
                PromiseBuiltin.rejectPromise(waiters.items[i].asCol(), err.read());
                waiters.items[i].drop();
            }
            waiters.freeItems();
            err.drop();
            return .undef;
        }
        st.items[3].replace(err);
        st.items[4] = boolean(true);
        return .undef;
    }

    fn queueNextThunk(frame: Frame) V {
        defer Builtins.release(frame.args);
        const st = frame.env[0].asCol();
        const chunks = st.items[0].asCol();
        if (chunks.items.len > 0) {
            const val = chunks.items[0];
            std.mem.copyForwards(V, chunks.items[0 .. chunks.items.len - 1], chunks.items[1..]);
            chunks.resizeItems(chunks.items.len - 1);
            return resolvedResult(val, false);
        }
        if (st.items[4].asBool()) {
            st.items[4] = boolean(false);
            const err = st.items[3];
            st.items[3] = .undef;
            return rejectedPromise(err);
        }
        if (st.items[2].asBool()) return resolvedResult(.undef, true);
        const p = Collection.makePromise();
        const waiters = st.items[1].asCol();
        waiters.pushItem(p.read());
        return p;
    }

    fn queueReturnThunk(frame: Frame) V {
        defer Builtins.release(frame.args);
        const st = frame.env[0].asCol();
        st.items[2] = boolean(true);
        const src = frame.env[1];
        if (comptime feat.streams) {
            if (src.isCol() and src.asCol().kind == .node_stream) NodeStream.destroyInternal(src.asCol(), .undef);
            if (src.isCol() and src.asCol().kind == .readline) NodeReadline.closeInterface(src.asCol());
        }
        return resolvedResult(Builtins.arg(frame.args, 0).read(), true);
    }

    fn makeQueueAdapter(src: V, is_rl: bool) V {
        const st = Collection.make(true, &.{ Collection.make(true, &.{}), Collection.make(true, &.{}), boolean(false), .undef, boolean(false) });
        defer st.drop();
        const st_c = st.asCol();
        const on_data = Callable.make(pushQueueData, 1, 0, &.{st.read()});
        defer on_data.drop();
        const on_end = Callable.make(pushQueueEnd, 0, 0, &.{st.read()});
        defer on_end.drop();
        const on_err = Callable.make(pushQueueErr, 1, 0, &.{st.read()});
        defer on_err.drop();
        if (comptime feat.streams) {
            if (is_rl) {
                const rl = src.asCol().data.readline.?;
                if (rl.closed) {
                    st_c.items[2] = boolean(true);
                } else {
                    rl.listeners[0].add(on_data, false);
                    rl.listeners[1].add(on_end, true);
                }
            } else {
                const ns = src.asCol().data.node_stream.?;
                if (!ns.errored.isUndef()) {
                    st_c.items[2] = boolean(true);
                    st_c.items[3].replace(ns.errored.read());
                    st_c.items[4] = boolean(true);
                } else if (ns.end_emitted or ns.closed or ns.destroyed) {
                    st_c.items[2] = boolean(true);
                } else {
                    ns.addListener("data", on_data, false);
                    ns.addListener("end", on_end, true);
                    ns.addListener("close", on_end, true);
                    ns.addListener("error", on_err, true);
                    ns.flowing = true;
                    ns.paused = false;
                    if (!ns.read_scheduled) {
                        ns.read_scheduled = true;
                        StreamRuntime.scheduleCol(.drain, src.asCol());
                    }
                }
            }
        }
        return Collection.make(false, &.{
            str("next"),   Callable.make(queueNextThunk, 0, 0, &.{ st.read(), src.read() }),
            str("return"), Callable.make(queueReturnThunk, 1, 0, &.{ st.read(), src }),
        });
    }

    fn webReaderNextThunk(frame: Frame) V {
        defer Builtins.release(frame.args);
        if (comptime !feat.streams) unreachable;
        return WebStreams.method("read", frame.env[0], &.{});
    }

    fn webReaderReturnThunk(frame: Frame) V {
        defer Builtins.release(frame.args);
        if (comptime !feat.streams) unreachable;
        WebStreams.method("releaseLock", frame.env[0], &.{}).drop();
        return resolvedResult(Builtins.arg(frame.args, 0).read(), true);
    }

    fn fsDirNextThunk(frame: Frame) V {
        defer Builtins.release(frame.args);
        if (comptime !feat.fs_os) unreachable;
        const dir_v = frame.env[0];
        const ent = FsDirObj.method("readSync", dir_v, &.{});
        if (pending != null) {
            ent.drop();
            return rejectedPromise(Flow.caught());
        }
        if (ent.isNil()) {
            if (!dir_v.asCol().data.fs_dir.?.closed) FsDirObj.method("closeSync", dir_v, &.{}).drop();
            return resolvedResult(.undef, true);
        }
        return resolvedResult(ent, false);
    }

    fn fsDirReturnThunk(frame: Frame) V {
        defer Builtins.release(frame.args);
        if (comptime !feat.fs_os) unreachable;
        const dir_v = frame.env[0];
        if (!dir_v.asCol().data.fs_dir.?.closed) FsDirObj.method("closeSync", dir_v, &.{}).drop();
        return resolvedResult(Builtins.arg(frame.args, 0).read(), true);
    }

    fn wrapFulfilledResult(frame: Frame) V {
        defer frame.releaseExtra(1);
        return GeneratorOps.makeIterResult(Builtins.arg(frame.args, 0), false);
    }

    fn syncNextThunk(frame: Frame) V {
        defer Builtins.release(frame.args);
        const item = GeneratorOps.iterNextStep(frame.env[0]);
        if (pending != null) return rejectedPromise(Flow.caught());
        const val = item orelse return resolvedResult(.undef, true);
        const wrapped = PromiseBuiltin.resolveValue(val);
        defer wrapped.drop();
        const cb = Callable.make(wrapFulfilledResult, 1, 0, &.{});
        defer cb.drop();
        return PromiseBuiltin.thenMethod(wrapped, &.{cb});
    }

    fn syncReturnThunk(frame: Frame) V {
        defer Builtins.release(frame.args);
        const iter_v = frame.env[0];
        const arg = Builtins.arg(frame.args, 0).read();
        if (iter_v.isCol() and iter_v.asCol().kind == .async_frame and iter_v.asCol().data.async_frame.?.gen_mode == .sync_gen) {
            const res = GeneratorOps.syncStep(iter_v.asCol(), .ret, arg);
            if (pending != null) {
                res.drop();
                return rejectedPromise(Flow.caught());
            }
            const p = Collection.makePromise();
            PromiseBuiltin.resolvePromise(p.asCol(), res);
            return p;
        }
        if (iter_v.isCol() and iter_v.asCol().kind == .object) {
            if (iter_v.asCol().lookup("return")) |rs| if (rs.* == .callable) {
                const res = rs.asCall().callWithReceiver(iter_v, &.{});
                arg.drop();
                if (pending != null) {
                    res.drop();
                    return rejectedPromise(Flow.caught());
                }
                return PromiseBuiltin.resolveValue(res);
            };
        }
        return resolvedResult(arg, true);
    }

    fn init(src: V) V {
        if (src.isCol()) {
            const c = src.asCol();
            if (c.kind == .async_frame and c.data.async_frame.?.gen_mode == .async_gen) return src;
            if (comptime feat.symbol) if (c.kind == .object) {
                if (c.lookupSymbol(SymbolRuntime.ASYNC_ITERATOR_ID)) |slot| if (slot.* == .callable) {
                    const it = slot.asCall().callWithReceiver(src, &.{});
                    src.drop();
                    if (pending != null) {
                        it.drop();
                        return .undef;
                    }
                    return it;
                };
            };
            if (comptime feat.streams) {
                if (c.kind == .node_stream) return makeQueueAdapter(src, false);
                if (c.kind == .readline) return makeQueueAdapter(src, true);
                if (c.kind == .web_stream and c.data.web_stream.?.kind == .readable) {
                    const reader = WebStreams.method("getReader", src, &.{});
                    src.drop();
                    if (pending != null) {
                        reader.drop();
                        return .undef;
                    }
                    return Collection.make(false, &.{
                        str("next"),   Callable.make(webReaderNextThunk, 0, 0, &.{reader.read()}),
                        str("return"), Callable.make(webReaderReturnThunk, 1, 0, &.{reader}),
                    });
                }
            }
            if (comptime feat.fs_os) {
                if (c.kind == .fs_dir) {
                    return Collection.make(false, &.{
                        str("next"),   Callable.make(fsDirNextThunk, 0, 0, &.{src.read()}),
                        str("return"), Callable.make(fsDirReturnThunk, 1, 0, &.{src}),
                    });
                }
            }
        }
        const sync_it = GeneratorOps.syncDelegateInit(src);
        if (pending != null) {
            sync_it.drop();
            return .undef;
        }
        return Collection.make(false, &.{
            str("next"),   Callable.make(syncNextThunk, 0, 0, &.{sync_it.read()}),
            str("return"), Callable.make(syncReturnThunk, 1, 0, &.{sync_it}),
        });
    }

    fn callMethod(iter_v: V, mode: u8, arg: V) V {
        if (iter_v.isCol() and iter_v.asCol().kind == .async_frame and iter_v.asCol().data.async_frame.?.gen_mode == .async_gen) {
            const rk: AsyncFrame.ReqKind = if (mode == 2) .throw else if (mode == 1) .ret else .next;
            return GeneratorOps.asyncEnqueue(iter_v.asCol(), rk, arg);
        }
        if (iter_v.isCol() and iter_v.asCol().kind == .object) {
            const mname: []const u8 = if (mode == 2) "throw" else if (mode == 1) "return" else "next";
            if (iter_v.asCol().lookup(mname)) |sl| if (sl.* == .callable) {
                const res = sl.asCall().callWithReceiver(iter_v, &.{arg});
                if (pending != null) {
                    res.drop();
                    return rejectedPromise(Flow.caught());
                }
                return PromiseBuiltin.resolveValue(res);
            };
            if (mode == 1) return resolvedResult(arg, true);
            if (mode == 2) return rejectedPromise(arg);
        }
        arg.drop();
        return rejectedPromise(Flow.makeNamedError("TypeError", str("Async iterator is missing next method")));
    }

    fn clearFromAsyncState(st: *Collection) void {
        for (st.items) |*slot| slot.replace(.undef);
    }

    fn finishRejectThunk(frame: Frame) V {
        defer Builtins.release(frame.args);
        PromiseBuiltin.rejectPromise(frame.env[0].asCol(), frame.env[1].read());
        return .undef;
    }

    fn rejectFromAsync(st: *Collection, err: V, close_iter: bool) V {
        const iter_v = st.items[0];
        const out_p = st.items[5];
        st.items[0] = .undef;
        st.items[5] = .undef;
        clearFromAsyncState(st);
        defer iter_v.drop();
        defer out_p.drop();
        if (close_iter and !iter_v.isUndef()) {
            const close_p = callMethod(iter_v, 1, .undef);
            defer close_p.drop();
            const on_ok = Callable.make(finishRejectThunk, 1, 0, &.{ out_p.read(), err.read() });
            const on_err = Callable.make(finishRejectThunk, 1, 0, &.{ out_p.read(), err });
            PromiseBuiltin.attachReaction(close_p.asCol(), .{ .on_fulfilled = on_ok, .on_rejected = on_err });
            return .undef;
        }
        PromiseBuiltin.rejectPromise(out_p.asCol(), err);
        return .undef;
    }

    fn resolveFromAsync(st: *Collection) V {
        const out_arr = st.items[1];
        const out_p = st.items[5];
        st.items[1] = .undef;
        st.items[5] = .undef;
        clearFromAsyncState(st);
        defer out_p.drop();
        PromiseBuiltin.resolvePromise(out_p.asCol(), out_arr);
        return .undef;
    }

    fn pushFromAsyncOut(out_arr: *Collection, val: V) void {
        out_arr.pushItem(val);
    }

    fn fromAsyncMapOk(frame: Frame) V {
        defer frame.releaseExtra(1);
        const mv = Builtins.arg(frame.args, 0);
        const st = frame.env[0].asCol();
        if (st.items[5].isUndef()) {
            mv.drop();
            return .undef;
        }
        pushFromAsyncOut(st.items[1].asCol(), mv);
        pumpFromAsync(st);
        return .undef;
    }

    fn fromAsyncMapErr(frame: Frame) V {
        defer frame.releaseExtra(1);
        const err = Builtins.arg(frame.args, 0);
        const st = frame.env[0].asCol();
        if (st.items[5].isUndef()) {
            err.drop();
            return .undef;
        }
        return rejectFromAsync(st, err, true);
    }

    fn fromAsyncStepOk(frame: Frame) V {
        defer frame.releaseExtra(1);
        const res = Builtins.arg(frame.args, 0);
        defer res.drop();
        const st = frame.env[0].asCol();
        if (st.items[5].isUndef()) return .undef;
        if (!res.isCol() or res.asCol().kind != .object) {
            return rejectFromAsync(st, Flow.makeNamedError("TypeError", str("Iterator result is not an object")), false);
        }
        const done_v = Collection.getBorrowed(res, str("done"));
        if (pending != null) {
            done_v.drop();
            return rejectFromAsync(st, Flow.caught(), false);
        }
        if (done_v.truth()) return resolveFromAsync(st);
        const val = Collection.getBorrowed(res, str("value"));
        if (pending != null) {
            val.drop();
            return rejectFromAsync(st, Flow.caught(), false);
        }
        const idx = st.items[4].asNum();
        st.items[4] = num(idx + 1);
        if (st.items[2].isCall()) {
            const mapped = st.items[2].asCall().callWithReceiver(st.items[3], &.{ val, num(idx) });
            if (pending != null) {
                mapped.drop();
                return rejectFromAsync(st, Flow.caught(), true);
            }
            const mp = PromiseBuiltin.resolveValue(mapped);
            defer mp.drop();
            const on_ok = Callable.make(fromAsyncMapOk, 1, 0, &.{st.read()});
            const on_err = Callable.make(fromAsyncMapErr, 1, 0, &.{st.read()});
            PromiseBuiltin.attachReaction(mp.asCol(), .{ .on_fulfilled = on_ok, .on_rejected = on_err });
            return .undef;
        }
        pushFromAsyncOut(st.items[1].asCol(), val);
        pumpFromAsync(st);
        return .undef;
    }

    fn fromAsyncStepErr(frame: Frame) V {
        defer frame.releaseExtra(1);
        const err = Builtins.arg(frame.args, 0);
        const st = frame.env[0].asCol();
        if (st.items[5].isUndef()) {
            err.drop();
            return .undef;
        }
        return rejectFromAsync(st, err, false);
    }

    fn pumpFromAsync(st: *Collection) void {
        const step_p = callMethod(st.items[0], 0, .undef);
        defer step_p.drop();
        const on_ok = Callable.make(fromAsyncStepOk, 1, 0, &.{st.read()});
        const on_err = Callable.make(fromAsyncStepErr, 1, 0, &.{st.read()});
        PromiseBuiltin.attachReaction(step_p.asCol(), .{ .on_fulfilled = on_ok, .on_rejected = on_err });
    }

    fn isDirectAsyncIterable(items: V) bool {
        if (!items.isCol()) return false;
        const c = items.asCol();
        if (c.kind == .async_frame and c.data.async_frame.?.gen_mode == .async_gen) return true;
        if (comptime feat.symbol) if (c.kind == .object) {
            if (c.lookupSymbol(SymbolRuntime.ASYNC_ITERATOR_ID)) |slot| {
                if (slot.* == .callable) return true;
            }
        };
        if (comptime feat.streams) {
            if (c.kind == .node_stream or c.kind == .readline) return true;
            if (c.kind == .web_stream and c.data.web_stream.?.kind == .readable) return true;
        }
        if (comptime feat.fs_os) if (c.kind == .fs_dir) return true;
        return false;
    }

    fn arrayLikeToArray(items: V) ?V {
        const len_v = Collection.getBorrowed(items, str("length"));
        defer len_v.drop();
        if (pending != null) return null;
        const raw = if (len_v.isUndef()) 0.0 else NumberBuiltin.toNumber(len_v);
        const int_len = if (std.math.isNan(raw)) 0.0 else @trunc(raw);
        const len: usize = if (int_len <= 0 or !std.math.isFinite(int_len)) 0 else @intFromFloat(@min(int_len, 4294967295.0));
        var pack: Pack = .{};
        defer pack.free();
        for (0..len) |i| {
            const elem = Collection.getBorrowed(items, Builtins.size(i));
            if (pending != null) {
                elem.drop();
                Builtins.release(pack.values.items);
                return null;
            }
            pack.add(elem);
        }
        return Collection.make(true, pack.values.items);
    }

    fn arrayFromAsync(args: []const V) V {
        if (!use_arc) fail("Promise and async require ARC");
        defer Builtins.release(args);
        const items = Builtins.arg(args, 0);
        const map_v = Builtins.arg(args, 1);
        const this_arg = Builtins.arg(args, 2);
        if (!map_v.isUndef() and !map_v.isCall())
            return rejectedPromise(Flow.makeNamedError("TypeError", str("Array.fromAsync mapFn must be a function")));
        if (items.isNil() or items.isUndef())
            return rejectedPromise(Flow.makeNamedError("TypeError", str("Cannot convert undefined or null to object")));
        if (comptime feat.symbol) if (items.isCol() and items.asCol().kind == .object) {
            if (items.asCol().lookupSymbol(SymbolRuntime.ASYNC_ITERATOR_ID)) |slot| {
                if (slot.* != .undef and slot.* != .nil and slot.* != .callable)
                    return rejectedPromise(Flow.makeNamedError("TypeError", str("Symbol.asyncIterator is not a function")));
            }
        };
        const iter_v: V = blk: {
            if (isDirectAsyncIterable(items) or Iterator.canIterate(items)) {
                break :blk init(items.read());
            }
            if (items.isCol() and items.asCol().kind == .object) {
                if (comptime feat.symbol) if (items.asCol().lookupSymbol(SymbolRuntime.ITERATOR_ID)) |slot| {
                    if (slot.* != .undef and slot.* != .nil and slot.* != .callable)
                        return rejectedPromise(Flow.makeNamedError("TypeError", str("Symbol.iterator is not a function")));
                };
                const arr = arrayLikeToArray(items) orelse return rejectedPromise(Flow.caught());
                break :blk init(arr);
            }
            const empty_p = Collection.makePromise();
            PromiseBuiltin.resolvePromise(empty_p.asCol(), Collection.make(true, &.{}));
            return empty_p;
        };
        if (pending != null) {
            iter_v.drop();
            return rejectedPromise(Flow.caught());
        }
        const out_p = Collection.makePromise();
        const st = Collection.make(true, &.{ iter_v, Collection.make(true, &.{}), map_v.read(), this_arg.read(), num(0), out_p.read() });
        defer st.drop();
        pumpFromAsync(st.asCol());
        return out_p;
    }
};
