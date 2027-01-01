// ES2025 DisposableStack and AsyncDisposableStack runtime implementation.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const Es2025Disposable = _zls.Es2025Disposable;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const PromiseBuiltin = _zls.PromiseBuiltin;
const SymbolRuntime = _zls.SymbolRuntime;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var pending: ?V = null;
// @jex-zls:end
pub const DisposableStackOps = struct {
    fn appendEntry(arr: *Collection, item: V) void {
        if (comptime @hasDecl(feat, "strict_acyclic") and feat.strict_acyclic) {
            if (item.storage()) |node| {
                Collection.epoch += 1;
                if (node.reaches(arr)) {
                    item.drop();
                    fail("cyclic reference");
                }
            }
        }

        arr.pushItem(item);
    }

    fn getDisposedThunk(frame: Frame) V {
        defer Builtins.release(frame.args);

        return frame.env[0].asCol().items[0];
    }

    fn useImpl(comptime is_async: bool, frame: Frame) V {
        defer Builtins.release(frame.args);

        const st = frame.env[0].asCol();
        const msg = if (is_async)
            "Cannot add values to a disposed AsyncDisposableStack"
        else
            "Cannot add values to a disposed DisposableStack";
        if (st.items[0].asBool()) return Flow.throwError("ReferenceError", msg);
        const checked = Es2025Disposable.checkDisposable(Builtins.arg(frame.args, 0).read(), is_async);
        if (pending != null) {
            checked.drop();
            return .undef;
        }

        if (!checked.isNil() and !checked.isUndef()) {
            appendEntry(st.items[1].asCol(), Collection.make(true, &.{ num(0), checked.read(), .undef }));
        }

        return checked;
    }

    fn useSyncThunk(frame: Frame) V {
        return useImpl(false, frame);
    }

    fn useAsyncThunk(frame: Frame) V {
        return useImpl(true, frame);
    }

    fn adoptThunk(frame: Frame) V {
        defer Builtins.release(frame.args);

        const st = frame.env[0].asCol();
        if (st.items[0].asBool()) {
            return Flow.throwError("ReferenceError", "Cannot add values to a disposed DisposableStack");
        }

        const val = Builtins.arg(frame.args, 0);
        const cb = Builtins.arg(frame.args, 1);
        if (!cb.isCall()) return Flow.throwError("TypeError", "onDispose must be a function");
        appendEntry(st.items[1].asCol(), Collection.make(true, &.{ num(1), val.read(), cb.read() }));
        return val.read();
    }

    fn deferThunk(frame: Frame) V {
        defer Builtins.release(frame.args);

        const st = frame.env[0].asCol();
        if (st.items[0].asBool()) {
            return Flow.throwError("ReferenceError", "Cannot add values to a disposed DisposableStack");
        }

        const cb = Builtins.arg(frame.args, 0);
        if (!cb.isCall()) return Flow.throwError("TypeError", "onDispose must be a function");
        appendEntry(st.items[1].asCol(), Collection.make(true, &.{ num(2), .undef, cb.read() }));
        return .undef;
    }

    fn moveImpl(comptime is_async: bool, frame: Frame) V {
        defer Builtins.release(frame.args);

        const st = frame.env[0].asCol();
        const msg = if (is_async)
            "Cannot move elements from a disposed AsyncDisposableStack"
        else
            "Cannot move elements from a disposed DisposableStack";
        if (st.items[0].asBool()) return Flow.throwError("ReferenceError", msg);
        const old_entries = st.items[1];
        st.items[1] = Collection.make(true, &.{});
        st.items[0] = boolean(true);
        return buildStack(is_async, old_entries);
    }

    fn moveSyncThunk(frame: Frame) V {
        return moveImpl(false, frame);
    }

    fn moveAsyncThunk(frame: Frame) V {
        return moveImpl(true, frame);
    }

    fn disposeSyncThunk(frame: Frame) V {
        defer Builtins.release(frame.args);

        const st = frame.env[0].asCol();
        if (st.items[0].asBool()) return .undef;
        st.items[0] = boolean(true);
        const entries = st.items[1];
        st.items[1] = Collection.make(true, &.{});
        defer entries.drop();

        const list = entries.asCol().items;
        var cur_err: ?V = null;
        var i: usize = list.len;
        while (i > 0) {
            i -= 1;
            const row = list[i].asCol().items;
            const kind: u8 = @intFromFloat(row[0].asNum());
            if (kind == 0) {
                Es2025Disposable.disposeSync(row[1]);
            } else if (kind == 1) {
                row[2].asCall().call(&.{row[1].read()}).drop();
            } else {
                row[2].asCall().call(&.{}).drop();
            }

            if (pending != null) {
                const de = Flow.caught();
                cur_err = if (cur_err) |prior|
                    Es2025Disposable.combineSuppressed(de, prior)
                else
                    de;
            }
        }

        if (cur_err) |err| pending = err;
        return .undef;
    }

    fn asyncRunEntry(row: []const V) V {
        if (comptime !feat.async_rt) unreachable;
        const kind: u8 = @intFromFloat(row[0].asNum());
        if (kind == 0) return Es2025Disposable.disposeAsync(row[1]);
        const raw = if (kind == 1)
            row[2].asCall().call(&.{row[1].read()})
        else
            row[2].asCall().call(&.{});
        if (pending != null) {
            raw.drop();
            const rej = Collection.makePromise();
            PromiseBuiltin.rejectPromise(rej.asCol(), Flow.caught());
            return rej;
        }

        return PromiseBuiltin.resolveValue(raw);
    }

    fn asyncAdvance(ctx_v: V) void {
        if (comptime !feat.async_rt) unreachable;
        defer ctx_v.drop();

        const ctx = ctx_v.asCol();
        var idx: usize = @intFromFloat(ctx.items[1].asNum());
        if (idx == 0) {
            const out_col = ctx.items[4].asCol();
            ctx.items[0].replace(.undef);
            if (ctx.items[3].asBool()) {
                const err = ctx.items[2];
                ctx.items[2] = .undef;
                PromiseBuiltin.rejectPromise(out_col, err);
            } else {
                PromiseBuiltin.resolvePromise(out_col, .undef);
            }

            return;
        }

        idx -= 1;
        ctx.items[1] = Builtins.size(idx);
        const step_p = asyncRunEntry(ctx.items[0].asCol().items[idx].asCol().items);
        defer step_p.drop();

        const on_f = Callable.make(asyncFulfillThunk, 1, 0, &.{ctx_v.read()});
        const on_r = Callable.make(asyncRejectThunk, 1, 0, &.{ctx_v.read()});
        PromiseBuiltin.attachReaction(step_p.asCol(), .{
            .on_fulfilled = on_f,
            .on_rejected = on_r,
        });
    }

    fn asyncFulfillThunk(frame: Frame) V {
        if (comptime !feat.async_rt) unreachable;
        defer Builtins.release(frame.args);

        asyncAdvance(frame.env[0].read());
        return .undef;
    }

    fn asyncRejectThunk(frame: Frame) V {
        if (comptime !feat.async_rt) unreachable;
        defer frame.releaseExtra(1);

        const de = Builtins.arg(frame.args, 0);
        const ctx_v = frame.env[0];
        const ctx = ctx_v.asCol();
        if (comptime @hasDecl(feat, "strict_acyclic") and feat.strict_acyclic) {
            if (de.storage()) |node| {
                Collection.epoch += 1;
                if (node.reaches(ctx)) {
                    de.drop();
                    fail("cyclic reference");
                }
            }
        }

        if (ctx.items[3].asBool()) {
            const prior = ctx.items[2];
            ctx.items[2] = Es2025Disposable.combineSuppressed(de, prior);
        } else {
            ctx.items[2].replace(de);
            ctx.items[3] = boolean(true);
        }

        asyncAdvance(ctx_v.read());
        return .undef;
    }

    fn disposeAsyncThunk(frame: Frame) V {
        defer Builtins.release(frame.args);

        if (comptime !feat.async_rt) fail("AsyncDisposableStack requires async runtime");
        const st = frame.env[0].asCol();
        if (st.items[0].asBool()) return PromiseBuiltin.resolveValue(.undef);
        st.items[0] = boolean(true);
        const entries = st.items[1];
        st.items[1] = Collection.make(true, &.{});
        const len = entries.asCol().items.len;
        if (len == 0) {
            entries.drop();
            return PromiseBuiltin.resolveValue(.undef);
        }

        const out_p = Collection.makePromise();
        const ctx_v = Collection.make(true, &.{
            entries,
            Builtins.size(len),
            .undef,
            boolean(false),
            out_p.read(),
        });
        asyncAdvance(ctx_v);
        return out_p;
    }

    fn buildStack(comptime is_async: bool, entries: V) V {
        const st = Collection.make(true, &.{ boolean(false), entries });
        defer st.drop();

        const disp_cb = if (is_async) disposeAsyncThunk else disposeSyncThunk;
        const disp_fn = Callable.make(disp_cb, 0, 0, &.{st.read()});
        const tag_name = if (is_async) "AsyncDisposableStack" else "DisposableStack";
        const tag_v = str(tag_name);
        const disp_key = str(if (is_async) "disposeAsync" else "dispose");
        const get_disposed = Callable.make(getDisposedThunk, 0, 0, &.{st.read()});
        const use_cb = if (is_async) useAsyncThunk else useSyncThunk;
        const use_fn = Callable.make(use_cb, 1, 0, &.{st.read()});
        const adopt_fn = Callable.make(adoptThunk, 2, 0, &.{st.read()});
        const defer_fn = Callable.make(deferThunk, 1, 0, &.{st.read()});
        const move_cb = if (is_async) moveAsyncThunk else moveSyncThunk;
        const move_fn = Callable.make(move_cb, 0, 0, &.{st.read()});
        if (comptime feat.symbol) {
            const sym = if (is_async)
                SymbolRuntime.makeWellKnown(SymbolRuntime.ASYNC_DISPOSE_ID, "Symbol.asyncDispose")
            else
                SymbolRuntime.makeWellKnown(SymbolRuntime.DISPOSE_ID, "Symbol.dispose");
            return Collection.make(false, &.{
                str("\x00tag"),
                tag_v,
                str("\x00g:disposed"),
                get_disposed,
                str("use"),
                use_fn,
                str("adopt"),
                adopt_fn,
                str("defer"),
                defer_fn,
                str("move"),
                move_fn,
                disp_key,
                disp_fn,
                sym,
                disp_fn.read(),
            });
        }

        return Collection.make(false, &.{
            str("\x00tag"),
            tag_v,
            str("\x00g:disposed"),
            get_disposed,
            str("use"),
            use_fn,
            str("adopt"),
            adopt_fn,
            str("defer"),
            defer_fn,
            str("move"),
            move_fn,
            disp_key,
            disp_fn,
        });
    }

    fn createSync(args: []const V) V {
        defer Builtins.release(args);

        if (!use_arc) fail("DisposableStack requires ARC");
        return buildStack(false, Collection.make(true, &.{}));
    }

    fn createAsync(args: []const V) V {
        defer Builtins.release(args);

        if (!use_arc) fail("AsyncDisposableStack requires ARC");
        if (comptime !feat.async_rt) fail("AsyncDisposableStack requires async runtime");
        return buildStack(true, Collection.make(true, &.{}));
    }

    fn isInstance(comptime is_async: bool, v: V) V {
        defer v.drop();

        if (!v.isCol() or v.asCol().kind != .object) return boolean(false);
        const tag = v.asCol().lookup("\x00tag") orelse return boolean(false);
        const want = if (is_async) "AsyncDisposableStack" else "DisposableStack";
        return boolean(tag.isStr() and std.mem.eql(u8, tag.asStr().bytes, want));
    }
};
