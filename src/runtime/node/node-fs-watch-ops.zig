// Native node:fs watch/promise watcher entrypoints (NodeFsWatchOps).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const AsyncIterOps = _zls.AsyncIterOps;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const EventLoop = _zls.EventLoop;
const Frame = _zls.Frame;
const NodeFs = _zls.NodeFs;
const NodeFsWatch = _zls.NodeFsWatch;
const RtHelpers = _zls.RtHelpers;
const SymbolRuntime = _zls.SymbolRuntime;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var global_io: std.Io = undefined;
// @jex-zls:end

pub const NodeFsWatchOps = struct {
    const ParsedOpts = NodeFsWatch.ParsedOpts;
    const drainWaiters = NodeFsWatch.drainWaiters;
    const formatStatSig = NodeFsWatch.formatStatSig;
    const makeAbortErr = NodeFsWatch.makeAbortErr;
    const onAbortSync = NodeFsWatch.onAbortSync;
    const pollStep = NodeFsWatch.pollStep;
    const pushArr = NodeFsWatch.pushArr;
    const shiftArr = NodeFsWatch.shiftArr;
    const snapshotDir = NodeFsWatch.snapshotDir;
    const syncCloseFn = NodeFsWatch.syncCloseFn;
    const syncOffFn = NodeFsWatch.syncOffFn;
    const syncOnFn = NodeFsWatch.syncOnFn;
    const syncOnceFn = NodeFsWatch.syncOnceFn;
    const syncRefFn = NodeFsWatch.syncRefFn;

    pub fn parseOpts(opt: V) ?ParsedOpts {
        var res: ParsedOpts = .{};
        if (opt.isUndef() or opt.isNil()) return res;
        if (opt.isStr()) {
            res.as_buf = std.ascii.eqlIgnoreCase(opt.asStr().bytes, "buffer");
            return res;
        }
        if (!opt.isCol() or opt.asCol().kind != .object) {
            _ = RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"options\" argument must be of type string or an object",
            );
            return null;
        }

        if (opt.asCol().lookup("encoding")) |es| {
            if (es.*.isStr()) res.as_buf = std.ascii.eqlIgnoreCase(es.asStr().bytes, "buffer");
        }
        if (opt.asCol().lookup("recursive")) |rs| {
            if (!rs.*.isUndef()) res.recursive = rs.truthy();
        }
        if (comptime feat.events) {
            if (opt.asCol().lookup("signal")) |ss| {
                if (!ss.*.isUndef() and !ss.*.isNil()) {
                    if (!ss.*.isCol() or ss.asCol().kind != .abort_signal) {
                        _ = RtHelpers.throwCodeError(
                            "TypeError",
                            "ERR_INVALID_ARG_TYPE",
                            "The \"options.signal\" property must be an instance of AbortSignal",
                        );
                        return null;
                    }
                    const sig = ss.asCol().data.abort_signal.?;
                    if (sig.aborted) {
                        res.aborted = true;
                        res.reason = sig.reason.read();
                    } else res.sig_col = ss.asCol();
                }
            }
        }

        return res;
    }

    pub fn makeState(path: []const u8, fst: anytype, is_promise: bool, as_buf: bool, recursive: bool) V {
        const is_dir = fst.kind == .directory;
        const file_sig: V = if (is_dir) .undef else formatStatSig(fst);
        const dir_snap: V = if (is_dir)
            (snapshotDir(path, recursive) orelse Collection.make(true, &.{}))
        else
            .undef;
        return Collection.make(true, &.{
            RtHelpers.makeStr(path),
            boolean(is_dir),
            file_sig,
            dir_snap,
            boolean(false),
            num(0),
            boolean(is_promise),
            Collection.make(true, &.{}),
            Collection.make(true, &.{}),
            Collection.make(true, &.{}),
            .undef,
            boolean(false),
            boolean(as_buf),
            .undef,
            .undef,
            boolean(recursive),
        });
    }

    pub fn makeWatcherObj(id: u64) V {
        const id_v = num(@floatFromInt(id));
        return Collection.make(false, &.{
            str("\x00tag"), str("FSWatcher"),
            str("on"),      Callable.make(syncOnFn, 2, 0, &.{id_v}),
            str("once"),    Callable.make(syncOnceFn, 2, 0, &.{id_v}),
            str("off"),     Callable.make(syncOffFn, 2, 0, &.{id_v}),
            str("close"),   Callable.make(syncCloseFn, 0, 0, &.{id_v}),
            str("ref"),     Callable.make(syncRefFn, 0, 0, &.{}),
            str("unref"),   Callable.make(syncRefFn, 0, 0, &.{}),
        });
    }

    pub fn watchSync(args: []const V) V {
        if (!use_arc) fail("fs.watch requires ARC");
        defer Builtins.release(args);
        const path = NodeFs.requirePath(args, 0) orelse return .undef;
        const a1 = Builtins.arg(args, 1);
        const listener_v: V = if (a1.isCall()) a1 else Builtins.arg(args, 2);
        var opts = parseOpts(if (a1.isCall()) .undef else a1) orelse return .undef;
        defer opts.reason.drop();
        const fst = std.Io.Dir.cwd().statFile(
            global_io,
            path,
            .{},
        ) catch |err| return NodeFs.throwFsError(err, "watch", path);

        if (opts.aborted) return makeWatcherObj(0);
        const id = NodeFsWatch.next_id;
        NodeFsWatch.next_id += 1;
        const st = makeState(path, fst, false, opts.as_buf, opts.recursive);
        defer st.drop();
        if (listener_v.isCall()) {
            const list = st.asCol().items[7].asCol();
            list.resizeItems(3);
            list.items[0] = str("change");
            list.items[1] = listener_v.read();
            list.items[2] = boolean(false);
        }

        if (comptime feat.events) {
            if (opts.sig_col) |sc| {
                const on_ab = Callable.make(onAbortSync, 1, 0, &.{num(@floatFromInt(id))});
                sc.data.abort_signal.?.addListener(sc, "abort", on_ab, true);
                st.asCol().items[13] = sc.read();
                st.asCol().items[14] = on_ab;
            }
        }
        const poll_cb = Callable.make(pollStep, 0, 0, &.{st.read()});
        st.asCol().items[5] = EventLoop.scheduleTimer(&.{ poll_cb, num(15) }, true);
        NodeFsWatch.watchers.append(
            allocator,
            .{ .id = id, .st = st.asCol() },
        ) catch @panic("out of memory");

        return makeWatcherObj(id);
    }

    pub fn selfAsyncIter(frame: Frame) V {
        defer Builtins.release(frame.args);
        return frame.receiver.read();
    }

    pub fn makeAsyncIterObj(next_fn: V, ret_fn: V) V {
        if (comptime feat.symbol) {
            const sym = SymbolRuntime.makeWellKnown(
                SymbolRuntime.ASYNC_ITERATOR_ID,
                "Symbol.asyncIterator",
            );
            return Collection.make(
                false,
                &.{ str("next"), next_fn, str("return"), ret_fn, sym, Callable.make(
                    selfAsyncIter,
                    0,
                    0,
                    &.{},
                ) },
            );
        }
        return Collection.make(false, &.{ str("next"), next_fn, str("return"), ret_fn });
    }

    pub fn onAbortPromise(frame: Frame) V {
        defer frame.releaseExtra(1);
        const ev = Builtins.arg(frame.args, 0);
        defer ev.drop();
        const st = frame.env[0].asCol();
        if (st.items[4].asBool()) return .undef;
        st.items[4] = boolean(true);
        _ = EventLoop.clearTimer(&.{st.items[5]});
        var reason: V = .undef;

        if (comptime feat.events) {
            if (ev.isCol() and ev.asCol().kind == .web_event) {
                const tgt = ev.asCol().data.web_event.?.target;
                if (tgt.isCol() and tgt.asCol().kind == .abort_signal) {
                    reason = tgt.asCol().data.abort_signal.?.reason.read();
                }
            }
        }
        st.items[2].replace(.undef);
        st.items[3].replace(.undef);
        const err = makeAbortErr(reason);

        if (st.items[9].asCol().items.len > 0) {
            drainWaiters(st.items[9].asCol(), err);
            err.drop();
            return .undef;
        }
        st.items[10].replace(err);
        st.items[11] = boolean(true);
        return .undef;
    }

    pub fn promiseNext(frame: Frame) V {
        defer Builtins.release(frame.args);
        const st = frame.env[0].asCol();
        if (shiftArr(st.items[8].asCol())) |item| {
            return AsyncIterOps.resolvedResult(item, false);
        }
        if (st.items[11].asBool()) {
            st.items[11] = boolean(false);
            const err = st.items[10];
            st.items[10] = .undef;
            return AsyncIterOps.rejectedPromise(err);
        }
        if (st.items[4].asBool()) return AsyncIterOps.resolvedResult(.undef, true);
        const p = Collection.makePromise();
        pushArr(st.items[9].asCol(), p.read());
        return p;
    }

    pub fn promiseReturn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const st = frame.env[0].asCol();
        if (!st.items[4].asBool()) {
            st.items[4] = boolean(true);
            _ = EventLoop.clearTimer(&.{st.items[5]});
            if (comptime feat.events) {
                if (frame.env[1].isCol() and frame.env[1].asCol().kind == .abort_signal and
                    frame.env[2].isCall())
                {
                    frame.env[1].asCol().data.abort_signal.?.removeListener("abort", frame.env[2]);
                }
            }
            st.items[2].replace(.undef);
            st.items[3].replace(.undef);
            st.items[8].replace(Collection.make(true, &.{}));
            drainWaiters(st.items[9].asCol(), null);
        }
        if (st.items[11].asBool()) {
            st.items[11] = boolean(false);
            st.items[10].replace(.undef);
        }
        return AsyncIterOps.resolvedResult(Builtins.arg(frame.args, 0).read(), true);
    }

    pub fn watchPromise(args: []const V) V {
        if (!use_arc) fail("fs.promises.watch requires ARC");
        defer Builtins.release(args);
        const path = NodeFs.requirePath(args, 0) orelse return .undef;
        const opts = parseOpts(Builtins.arg(args, 1)) orelse return .undef;
        if (opts.aborted) {
            const st = Collection.make(true, &.{
                str(""),
                boolean(false),
                .undef,
                .undef,
                boolean(true),
                num(0),
                boolean(true),
                Collection.make(true, &.{}),
                Collection.make(true, &.{}),
                Collection.make(true, &.{}),
                makeAbortErr(opts.reason),
                boolean(true),
                boolean(opts.as_buf),
                .undef,
                .undef,
                boolean(opts.recursive),
            });
            defer st.drop();
            return makeAsyncIterObj(
                Callable.make(promiseNext, 0, 0, &.{st.read()}),
                Callable.make(promiseReturn, 1, 0, &.{ st.read(), .undef, .undef }),
            );
        }
        const fst = std.Io.Dir.cwd().statFile(
            global_io,
            path,
            .{},
        ) catch |err| return NodeFs.throwFsError(err, "watch", path);
        const st = makeState(path, fst, true, opts.as_buf, opts.recursive);

        defer st.drop();
        var on_abort_v: V = .undef;
        defer on_abort_v.drop();
        if (comptime feat.events) {
            if (opts.sig_col) |sc| {
                on_abort_v = Callable.make(onAbortPromise, 1, 0, &.{st.read()});
                sc.data.abort_signal.?.addListener(sc, "abort", on_abort_v, true);
            }
        }
        const poll_cb = Callable.make(pollStep, 0, 0, &.{st.read()});
        st.asCol().items[5] = EventLoop.scheduleTimer(&.{ poll_cb, num(15) }, true);
        const sig_v: V = if (opts.sig_col) |sc| sc.read() else .undef;

        return makeAsyncIterObj(
            Callable.make(promiseNext, 0, 0, &.{st.read()}),
            Callable.make(promiseReturn, 1, 0, &.{ st.read(), sig_v, on_abort_v.read() }),
        );
    }
};
