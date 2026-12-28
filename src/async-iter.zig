// Native for-await-of async iterable adapters for async generators, streams, readline, fs.Dir, and sync fallback.
const AsyncIterOps = struct {
    fn resolvedResult(val: V, done: bool) V {
        const p = Collection.makePromise();
        PromiseBuiltin.resolvePromise(p.collection, GeneratorOps.makeIterResult(val, done));
        return p;
    }

    fn rejectedPromise(err: V) V {
        const p = Collection.makePromise();
        PromiseBuiltin.rejectPromise(p.collection, err);
        return p;
    }

    fn pushQueueData(frame: Frame) V {
        defer Builtins.release(frame.args);
        const st = frame.env[0].collection; // [chunks_arr, waiters_arr, ended_bool, err_v, has_err]
        if (st.items[2].boolean) return .undef;
        const chunk = Builtins.arg(frame.args, 0).read();
        const waiters = st.items[1].collection;
        if (waiters.items.len > 0) {
            const p_v = waiters.items[0];
            std.mem.copyForwards(V, waiters.items[0 .. waiters.items.len - 1], waiters.items[1..]);
            waiters.items = allocator.realloc(waiters.items, waiters.items.len - 1) catch @panic("out of memory");
            defer p_v.drop();
            PromiseBuiltin.resolvePromise(p_v.collection, GeneratorOps.makeIterResult(chunk, false));
            return .undef;
        }
        const chunks = st.items[0].collection;
        const len = chunks.items.len;
        chunks.items = allocator.realloc(chunks.items, len + 1) catch @panic("out of memory");
        chunks.items[len] = chunk;
        return .undef;
    }

    fn pushQueueEnd(frame: Frame) V {
        defer Builtins.release(frame.args);
        const st = frame.env[0].collection;
        if (st.items[2].boolean) return .undef;
        st.items[2] = boolean(true);
        const waiters = st.items[1].collection;
        var i: usize = 0;
        while (i < waiters.items.len) : (i += 1) {
            PromiseBuiltin.resolvePromise(waiters.items[i].collection, GeneratorOps.makeIterResult(.undef, true));
            waiters.items[i].drop();
        }
        allocator.free(waiters.items);
        waiters.items = &.{};
        return .undef;
    }

    fn pushQueueErr(frame: Frame) V {
        defer Builtins.release(frame.args);
        const st = frame.env[0].collection;
        if (st.items[2].boolean) return .undef;
        st.items[2] = boolean(true);
        const err = Builtins.arg(frame.args, 0).read();
        const waiters = st.items[1].collection;
        if (waiters.items.len > 0) {
            var i: usize = 0;
            while (i < waiters.items.len) : (i += 1) {
                PromiseBuiltin.rejectPromise(waiters.items[i].collection, err.read());
                waiters.items[i].drop();
            }
            allocator.free(waiters.items);
            waiters.items = &.{};
            err.drop();
            return .undef;
        }
        st.items[3].replace(err);
        st.items[4] = boolean(true);
        return .undef;
    }

    fn queueNextThunk(frame: Frame) V {
        defer Builtins.release(frame.args);
        const st = frame.env[0].collection;
        const chunks = st.items[0].collection;
        if (chunks.items.len > 0) {
            const val = chunks.items[0];
            std.mem.copyForwards(V, chunks.items[0 .. chunks.items.len - 1], chunks.items[1..]);
            chunks.items = allocator.realloc(chunks.items, chunks.items.len - 1) catch @panic("out of memory");
            return resolvedResult(val, false);
        }
        if (st.items[4].boolean) {
            st.items[4] = boolean(false);
            const err = st.items[3];
            st.items[3] = .undef;
            return rejectedPromise(err);
        }
        if (st.items[2].boolean) return resolvedResult(.undef, true);
        const p = Collection.makePromise();
        const waiters = st.items[1].collection;
        const len = waiters.items.len;
        waiters.items = allocator.realloc(waiters.items, len + 1) catch @panic("out of memory");
        waiters.items[len] = p.read();
        return p;
    }

    fn queueReturnThunk(frame: Frame) V {
        defer Builtins.release(frame.args);
        const st = frame.env[0].collection;
        st.items[2] = boolean(true);
        const src = frame.env[1];
        if (comptime feat.streams) {
            if (src == .collection and src.collection.kind == .node_stream) NodeStream.destroyInternal(src.collection, .undef);
            if (src == .collection and src.collection.kind == .readline) NodeReadline.closeInterface(src.collection);
        }
        return resolvedResult(Builtins.arg(frame.args, 0).read(), true);
    }

    fn makeQueueAdapter(src: V, is_rl: bool) V {
        const st = Collection.make(true, &.{ Collection.make(true, &.{}), Collection.make(true, &.{}), boolean(false), .undef, boolean(false) });
        defer st.drop();
        const st_c = st.collection;
        const on_data = Callable.make(pushQueueData, 1, 0, &.{st.read()});
        defer on_data.drop();
        const on_end = Callable.make(pushQueueEnd, 0, 0, &.{st.read()});
        defer on_end.drop();
        const on_err = Callable.make(pushQueueErr, 1, 0, &.{st.read()});
        defer on_err.drop();
        if (comptime feat.streams) {
            if (is_rl) {
                const rl = src.collection.readline.?;
                if (rl.closed) {
                    st_c.items[2] = boolean(true);
                } else {
                    rl.listeners[0].add(on_data, false);
                    rl.listeners[1].add(on_end, true);
                }
            } else {
                const ns = src.collection.node_stream.?;
                if (ns.errored != .undef) {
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
                        StreamRuntime.scheduleCol(.drain, src.collection);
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
        if (ent == .nil) {
            if (!dir_v.collection.fs_dir.?.closed) FsDirObj.method("closeSync", dir_v, &.{}).drop();
            return resolvedResult(.undef, true);
        }
        return resolvedResult(ent, false);
    }

    fn fsDirReturnThunk(frame: Frame) V {
        defer Builtins.release(frame.args);
        if (comptime !feat.fs_os) unreachable;
        const dir_v = frame.env[0];
        if (!dir_v.collection.fs_dir.?.closed) FsDirObj.method("closeSync", dir_v, &.{}).drop();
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
        if (iter_v == .collection and iter_v.collection.kind == .async_frame and iter_v.collection.async_frame.?.gen_mode == .sync_gen) {
            const res = GeneratorOps.syncStep(iter_v.collection, .ret, arg);
            if (pending != null) {
                res.drop();
                return rejectedPromise(Flow.caught());
            }
            const p = Collection.makePromise();
            PromiseBuiltin.resolvePromise(p.collection, res);
            return p;
        }
        if (iter_v == .collection and iter_v.collection.kind == .object) {
            if (iter_v.collection.lookup("return")) |rs| if (rs.* == .callable) {
                const res = rs.callable.callWithReceiver(iter_v, &.{});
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
        if (src == .collection) {
            const c = src.collection;
            if (c.kind == .async_frame and c.async_frame.?.gen_mode == .async_gen) return src;
            if (comptime feat.symbol) if (c.kind == .object) {
                if (c.lookupSymbol(SymbolRuntime.ASYNC_ITERATOR_ID)) |slot| if (slot.* == .callable) {
                    const it = slot.callable.callWithReceiver(src, &.{});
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
                if (c.kind == .web_stream and c.web_stream.?.kind == .readable) {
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
        if (iter_v == .collection and iter_v.collection.kind == .async_frame and iter_v.collection.async_frame.?.gen_mode == .async_gen) {
            const rk: AsyncFrame.ReqKind = if (mode == 2) .throw else if (mode == 1) .ret else .next;
            return GeneratorOps.asyncEnqueue(iter_v.collection, rk, arg);
        }
        if (iter_v == .collection and iter_v.collection.kind == .object) {
            const mname: []const u8 = if (mode == 2) "throw" else if (mode == 1) "return" else "next";
            if (iter_v.collection.lookup(mname)) |sl| if (sl.* == .callable) {
                const res = sl.callable.callWithReceiver(iter_v, &.{arg});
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
        PromiseBuiltin.rejectPromise(frame.env[0].collection, frame.env[1].read());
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
        if (close_iter and iter_v != .undef) {
            const close_p = callMethod(iter_v, 1, .undef);
            defer close_p.drop();
            const on_ok = Callable.make(finishRejectThunk, 1, 0, &.{ out_p.read(), err.read() });
            const on_err = Callable.make(finishRejectThunk, 1, 0, &.{ out_p.read(), err });
            PromiseBuiltin.attachReaction(close_p.collection, .{ .on_fulfilled = on_ok, .on_rejected = on_err });
            return .undef;
        }
        PromiseBuiltin.rejectPromise(out_p.collection, err);
        return .undef;
    }

    fn resolveFromAsync(st: *Collection) V {
        const out_arr = st.items[1];
        const out_p = st.items[5];
        st.items[1] = .undef;
        st.items[5] = .undef;
        clearFromAsyncState(st);
        defer out_p.drop();
        PromiseBuiltin.resolvePromise(out_p.collection, out_arr);
        return .undef;
    }

    fn pushFromAsyncOut(out_arr: *Collection, val: V) void {
        const len = out_arr.items.len;
        out_arr.items = allocator.realloc(out_arr.items, len + 1) catch @panic("out of memory");
        out_arr.items[len] = val;
    }

    fn fromAsyncMapOk(frame: Frame) V {
        defer frame.releaseExtra(1);
        const mv = Builtins.arg(frame.args, 0);
        const st = frame.env[0].collection;
        if (st.items[5] == .undef) {
            mv.drop();
            return .undef;
        }
        pushFromAsyncOut(st.items[1].collection, mv);
        pumpFromAsync(st);
        return .undef;
    }

    fn fromAsyncMapErr(frame: Frame) V {
        defer frame.releaseExtra(1);
        const err = Builtins.arg(frame.args, 0);
        const st = frame.env[0].collection;
        if (st.items[5] == .undef) {
            err.drop();
            return .undef;
        }
        return rejectFromAsync(st, err, true);
    }

    fn fromAsyncStepOk(frame: Frame) V {
        defer frame.releaseExtra(1);
        const res = Builtins.arg(frame.args, 0);
        defer res.drop();
        const st = frame.env[0].collection;
        if (st.items[5] == .undef) return .undef;
        if (res != .collection or res.collection.kind != .object) {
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
        const idx = st.items[4].num;
        st.items[4] = num(idx + 1);
        if (st.items[2] == .callable) {
            const mapped = st.items[2].callable.callWithReceiver(st.items[3], &.{ val, num(idx) });
            if (pending != null) {
                mapped.drop();
                return rejectFromAsync(st, Flow.caught(), true);
            }
            const mp = PromiseBuiltin.resolveValue(mapped);
            defer mp.drop();
            const on_ok = Callable.make(fromAsyncMapOk, 1, 0, &.{st.read()});
            const on_err = Callable.make(fromAsyncMapErr, 1, 0, &.{st.read()});
            PromiseBuiltin.attachReaction(mp.collection, .{ .on_fulfilled = on_ok, .on_rejected = on_err });
            return .undef;
        }
        pushFromAsyncOut(st.items[1].collection, val);
        pumpFromAsync(st);
        return .undef;
    }

    fn fromAsyncStepErr(frame: Frame) V {
        defer frame.releaseExtra(1);
        const err = Builtins.arg(frame.args, 0);
        const st = frame.env[0].collection;
        if (st.items[5] == .undef) {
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
        PromiseBuiltin.attachReaction(step_p.collection, .{ .on_fulfilled = on_ok, .on_rejected = on_err });
    }

    fn isDirectAsyncIterable(items: V) bool {
        if (items != .collection) return false;
        const c = items.collection;
        if (c.kind == .async_frame and c.async_frame.?.gen_mode == .async_gen) return true;
        if (comptime feat.symbol) if (c.kind == .object) {
            if (c.lookupSymbol(SymbolRuntime.ASYNC_ITERATOR_ID)) |slot| {
                if (slot.* == .callable) return true;
            }
        };
        if (comptime feat.streams) {
            if (c.kind == .node_stream or c.kind == .readline) return true;
            if (c.kind == .web_stream and c.web_stream.?.kind == .readable) return true;
        }
        if (comptime feat.fs_os) if (c.kind == .fs_dir) return true;
        return false;
    }

    fn arrayLikeToArray(items: V) ?V {
        const len_v = Collection.getBorrowed(items, str("length"));
        defer len_v.drop();
        if (pending != null) return null;
        const raw = if (len_v == .undef) 0.0 else NumberBuiltin.toNumber(len_v);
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
        if (map_v != .undef and map_v != .callable)
            return rejectedPromise(Flow.makeNamedError("TypeError", str("Array.fromAsync mapFn must be a function")));
        if (items == .nil or items == .undef)
            return rejectedPromise(Flow.makeNamedError("TypeError", str("Cannot convert undefined or null to object")));
        if (comptime feat.symbol) if (items == .collection and items.collection.kind == .object) {
            if (items.collection.lookupSymbol(SymbolRuntime.ASYNC_ITERATOR_ID)) |slot| {
                if (slot.* != .undef and slot.* != .nil and slot.* != .callable)
                    return rejectedPromise(Flow.makeNamedError("TypeError", str("Symbol.asyncIterator is not a function")));
            }
        };
        const iter_v: V = blk: {
            if (isDirectAsyncIterable(items) or Iterator.canIterate(items)) {
                break :blk init(items.read());
            }
            if (items == .collection and items.collection.kind == .object) {
                if (comptime feat.symbol) if (items.collection.lookupSymbol(SymbolRuntime.ITERATOR_ID)) |slot| {
                    if (slot.* != .undef and slot.* != .nil and slot.* != .callable)
                        return rejectedPromise(Flow.makeNamedError("TypeError", str("Symbol.iterator is not a function")));
                };
                const arr = arrayLikeToArray(items) orelse return rejectedPromise(Flow.caught());
                break :blk init(arr);
            }
            const empty_p = Collection.makePromise();
            PromiseBuiltin.resolvePromise(empty_p.collection, Collection.make(true, &.{}));
            return empty_p;
        };
        if (pending != null) {
            iter_v.drop();
            return rejectedPromise(Flow.caught());
        }
        const out_p = Collection.makePromise();
        const st = Collection.make(true, &.{ iter_v, Collection.make(true, &.{}), map_v.read(), this_arg.read(), num(0), out_p.read() });
        defer st.drop();
        pumpFromAsync(st.collection);
        return out_p;
    }
};
