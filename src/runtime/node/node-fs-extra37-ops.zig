// Native node:fs watchFile and fs/promises helpers (NodeFs37Ops).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const BufferBuiltin = _zls.BufferBuiltin;
const BufferEncoding = _zls.BufferEncoding;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const EventLoop = _zls.EventLoop;
const Flow = _zls.Flow;
const IoPool = _zls.IoPool;
const NodeFs = _zls.NodeFs;
const NodeFs37 = _zls.NodeFs37;
const PromiseBuiltin = _zls.PromiseBuiltin;
const RtHelpers = _zls.RtHelpers;
const String = _zls.String;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end

pub const NodeFs37Ops = struct {
    const eq = NodeFs37.eq;
    const findWatcherByPath = NodeFs37.findWatcherByPath;
    const makeStatWatcher = NodeFs37.makeStatWatcher;
    const parseWatchInterval = NodeFs37.parseWatchInterval;
    const pushListener = NodeFs37.pushListener;
    const removeListenerAt = NodeFs37.removeListenerAt;
    const statOrZero = NodeFs37.statOrZero;
    const stopWatcherAt = NodeFs37.stopWatcherAt;
    const watchFileTick = NodeFs37.watchFileTick;

    pub fn watchFile(args: []const V) V {
        if (comptime !feat.async_rt) fail("fs.watchFile requires async runtime");
        if (!use_arc) fail("fs.watchFile requires ARC");
        defer Builtins.release(args);
        const path = NodeFs.requirePath(args, 0) orelse return .undef;
        const a1 = Builtins.arg(args, 1);
        const has_opts = !a1.isCall();
        const listener_v = if (has_opts) Builtins.arg(args, 2) else a1;
        if (!listener_v.isCall()) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"listener\" argument must be of type function",
            );
        }
        const opt_arg: V = if (has_opts) a1 else .undef;
        const interval_ms = parseWatchInterval(opt_arg) orelse return .undef;

        if (findWatcherByPath(path)) |idx| {
            const existing = NodeFs37.watchers.items[idx].asCol();
            pushListener(existing.items[2].asCol(), listener_v.read());
            return makeStatWatcher(@intFromFloat(existing.items[5].asNum()));
        }
        const id = NodeFs37.next_watcher_id;
        NodeFs37.next_watcher_id += 1;
        const path_v = args[0].read();
        const prev_stats = statOrZero(path_v);
        const listeners = Collection.make(true, &.{listener_v.read()});
        const st = Collection.make(true, &.{
            path_v,
            prev_stats,
            listeners,
            num(0),
            boolean(true),
            num(@floatFromInt(id)),
        });
        const poll_cb = Callable.make(watchFileTick, 0, 0, &.{st.read()});
        st.asCol().items[3] = EventLoop.scheduleTimer(&.{ poll_cb, num(interval_ms) }, true);
        NodeFs37.watchers.append(allocator, st) catch @panic("out of memory");

        return makeStatWatcher(id);
    }

    pub fn unwatchFile(args: []const V) V {
        defer Builtins.release(args);
        const path = NodeFs.requirePath(args, 0) orelse return .undef;
        const listener_v = Builtins.arg(args, 1);
        if (!listener_v.isUndef() and !listener_v.isCall()) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"listener\" argument must be of type function",
            );
        }
        var i = NodeFs37.watchers.items.len;
        while (i > 0) {
            i -= 1;
            const st = NodeFs37.watchers.items[i].asCol();
            if (!eq(u8, st.items[0].asStr().bytes, path)) continue;
            if (listener_v.isUndef()) {
                stopWatcherAt(i);
                continue;
            }
            const list = st.items[2].asCol();
            var j = list.items.len;
            while (j > 0) {
                j -= 1;
                if (V.same(list.items[j], listener_v)) {
                    removeListenerAt(list, j);
                    break;
                }
            }
            if (list.items.len == 0) stopWatcherAt(i);
        }

        return .undef;
    }

    pub const FspCtx = struct {
        promise: V,
        enc: ?BufferEncoding = null,
        throw_if_no_entry: bool = true,
        want_bigint: bool = false,
    };

    pub fn decodeFspUtf8Fast(raw: []const u8) V {
        if (raw.len == 0) return str("");
        if (comptime use_arc) {
            const mem = String.allocInline(raw.len);
            @memcpy(mem.dst, raw);
            if (Builtins.isAscii(mem.dst)) return String.finishInline(mem, raw.len, 1);
            if (std.unicode.utf8ValidateSlice(mem.dst)) {
                return String.finishInline(mem, raw.len, 2);
            }
            String.dropInline(mem);
        }
        return BufferBuiltin.decodeBytes(raw, .utf8);
    }

    pub fn onFspDone(done: *IoPool.DoneJob) void {
        if (comptime !feat.async_rt) return;
        const ctx: *FspCtx = @ptrCast(@alignCast(done.ctx.?));
        const p = ctx.promise;
        const enc = ctx.enc;
        const throw_missing = ctx.throw_if_no_entry;
        const want_bigint = ctx.want_bigint;
        IoPool.work_alloc.destroy(ctx);
        defer p.drop();

        if (done.fs_err) |err| {
            if ((done.kind == .fs_stat or done.kind == .fs_lstat) and
                !throw_missing and (err == error.FileNotFound or err == error.NotDir))
            {
                PromiseBuiltin.resolvePromise(p.asCol(), .undef);
                return;
            }
            _ = NodeFs.throwFsError(err, done.err_op, done.err_path orelse "");
            PromiseBuiltin.rejectPromise(p.asCol(), Flow.caught());
            return;
        }

        switch (done.kind) {
            .fs_read_file => {
                const raw = done.bytes orelse &.{};
                const val = if (enc) |e|
                    (if (e == .utf8)
                        decodeFspUtf8Fast(raw)
                    else
                        BufferBuiltin.decodeBytes(raw, e))
                else
                    BufferBuiltin.makeFromRaw(allocator.dupe(u8, raw) catch @panic("out of memory"), true);
                PromiseBuiltin.resolvePromise(p.asCol(), val);
            },
            .fs_write_file, .fs_append_file => {
                PromiseBuiltin.resolvePromise(p.asCol(), .undef);
            },
            .fs_stat, .fs_lstat => {
                PromiseBuiltin.resolvePromise(p.asCol(), NodeFs.buildStats(done.stat.?, want_bigint));
            },
            else => {},
        }
    }

    pub fn fspReadFile(args: []const V) V {
        if (comptime !feat.async_rt) fail("Promise and async require async runtime");
        if (!use_arc) fail("fs.promises.readFile requires ARC");
        defer Builtins.release(args);
        const path = NodeFs.requirePath(args, 0) orelse return NodeFs.wrapAsync(.undef);
        const opt = Builtins.arg(args, 1);
        const has_enc_opt = opt.isStr() or (opt.isCol() and opt.asCol().kind == .object and blk: {
            const slot = opt.asCol().lookup("encoding") orelse break :blk false;
            break :blk !slot.*.isUndef() and !slot.*.isNil();
        });
        const enc = NodeFs.optEncoding(opt);
        if (has_enc_opt and enc == null) {
            _ = Flow.throwError("TypeError", "Unknown encoding");
            return NodeFs.wrapAsync(.undef);
        }
        const p = Collection.makePromise();
        const ctx = IoPool.work_alloc.create(FspCtx) catch @panic("out of memory");
        ctx.* = .{ .promise = p.read(), .enc = enc };
        IoPool.submit(.{
            .kind = .fs_read_file,
            .path = IoPool.dupeBytes(path),
            .ctx = ctx,
            .on_done = onFspDone,
        });
        return p;
    }

    pub fn fspWriteFile(args: []const V) V {
        if (comptime !feat.async_rt) fail("Promise and async require async runtime");
        if (!use_arc) fail("fs.promises.writeFile requires ARC");
        defer Builtins.release(args);
        const path = NodeFs.requirePath(args, 0) orelse return NodeFs.wrapAsync(.undef);
        const opt = Builtins.arg(args, 2);
        const enc_in = NodeFs.encodeInput(
            Builtins.arg(args, 1),
            opt,
        ) orelse return NodeFs.wrapAsync(.undef);
        defer if (enc_in.owned) |o| allocator.free(o);
        const flag: []const u8 = if (opt.isCol() and opt.asCol().kind == .object) blk: {
            const sl = opt.asCol().lookup("flag") orelse break :blk "w";
            break :blk if (sl.*.isStr()) sl.asStr().bytes else "w";
        } else "w";
        const excl_w = eq(u8, flag, "wx") or eq(u8, flag, "wx+") or eq(u8, flag, "xw") or eq(u8, flag, "xw+");
        const excl_a = eq(u8, flag, "ax") or eq(u8, flag, "ax+") or eq(u8, flag, "xa") or eq(u8, flag, "xa+");
        const append = eq(u8, flag, "a") or eq(u8, flag, "a+");
        const p = Collection.makePromise();
        const ctx = IoPool.work_alloc.create(FspCtx) catch @panic("out of memory");
        ctx.* = .{ .promise = p.read() };
        IoPool.submit(.{
            .kind = .fs_write_file,
            .path = IoPool.dupeBytes(path),
            .data = IoPool.dupeBytes(enc_in.bytes),
            .flag_excl = excl_w or excl_a,
            .flag_trunc = excl_w,
            .flag_append = append,
            .ctx = ctx,
            .on_done = onFspDone,
        });

        return p;
    }

    pub fn fspStat(args: []const V, comptime follow: bool) V {
        if (comptime !feat.async_rt) fail("Promise and async require async runtime");
        if (!use_arc) fail("fs.promises.stat requires ARC");
        defer Builtins.release(args);
        const path = NodeFs.requirePath(args, 0) orelse return NodeFs.wrapAsync(.undef);
        const opts = NodeFs.parseStatOpts(Builtins.arg(args, 1)) orelse return NodeFs.wrapAsync(.undef);
        const p = Collection.makePromise();
        const ctx = IoPool.work_alloc.create(FspCtx) catch @panic("out of memory");
        ctx.* = .{
            .promise = p.read(),
            .throw_if_no_entry = opts.throw_if_no_entry,
            .want_bigint = opts.want_bigint,
        };
        IoPool.submit(.{
            .kind = if (follow) .fs_stat else .fs_lstat,
            .path = IoPool.dupeBytes(path),
            .ctx = ctx,
            .on_done = onFspDone,
        });
        return p;
    }

    pub fn cleanup() void {
        while (NodeFs37.watchers.items.len > 0) {
            stopWatcherAt(NodeFs37.watchers.items.len - 1);
        }
        NodeFs37.watchers.deinit(allocator);
        NodeFs37.watchers = .empty;
    }
};
