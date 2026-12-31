// Stage 9 node:fs additions: readvSync, writevSync, mkdtempDisposable, openAsBlob, watchFile/unwatchFile.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const BlobBuiltin = _zls.BlobBuiltin;
const BlobObj = _zls.BlobObj;
const BufferBuiltin = _zls.BufferBuiltin;
const BufferEncoding = _zls.BufferEncoding;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const EventLoop = _zls.EventLoop;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const FsFdTable = _zls.FsFdTable;
const IoPool = _zls.IoPool;
const NodeFs = _zls.NodeFs;
const NodeFsExtra = _zls.NodeFsExtra;
const PromiseBuiltin = _zls.PromiseBuiltin;
const RtHelpers = _zls.RtHelpers;
const String = _zls.String;
const SymbolRuntime = _zls.SymbolRuntime;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var global_io: std.Io = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const NodeFs37 = struct {
    const eq = std.mem.eql;

    var next_watcher_id: u64 = 1;
    var watchers: std.ArrayList(V) = .empty;

    fn parsePos(v: V) ?(?u64) {
        if (v.isUndef() or v.isNil()) return @as(?u64, null);
        const x = FsFdTable.checkInt(
            v,
            0.0,
            FsFdTable.max_safe_int,
            "The \"position\" argument must be of type number",
            "The value of \"position\" is out of range",
        ) orelse return null;
        return @as(?u64, @intFromFloat(x));
    }

    fn validateBuffers(v: V) ?[]const V {
        if (!v.isCol() or v.asCol().kind != .array) {
            _ = RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"buffers\" argument must be an instance of Array");
            return null;
        }
        const items = v.asCol().items;
        for (items) |item| {
            if (FsFdTable.extractWritableBytes(item) == null) {
                _ = RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"buffers\" argument must be an Array of ArrayBufferView");
                return null;
            }
        }
        return items;
    }

    fn readvSync(args: []const V) V {
        if (!use_arc) fail("fs.readvSync requires ARC");
        defer Builtins.release(args);
        const fd = FsFdTable.requireFd(Builtins.arg(args, 0), "readv") orelse return .undef;
        const items = validateBuffers(Builtins.arg(args, 1)) orelse return .undef;
        const pos_opt = parsePos(Builtins.arg(args, 2)) orelse return .undef;
        const ent = FsFdTable.getEntry(fd, "readv", true, false) orelse return .undef;
        var total: usize = 0;
        var cur_pos: ?u64 = pos_opt;
        for (items) |item| {
            const dst = FsFdTable.extractWritableBytes(item).?;
            if (dst.len == 0) continue;
            const read_at = cur_pos orelse ent.pos;
            const n = ent.file.readPositionalAll(global_io, dst, read_at) catch |err|
                return NodeFs.throwFsError(err, "readv", "");
            total += n;
            if (cur_pos) |p| {
                cur_pos = p + @as(u64, @intCast(n));
            } else {
                ent.pos += @as(u64, @intCast(n));
            }
            if (n < dst.len) break;
        }
        return Builtins.size(total);
    }

    fn writevSync(args: []const V) V {
        defer Builtins.release(args);
        const fd = FsFdTable.requireFd(Builtins.arg(args, 0), "writev") orelse return .undef;
        const items = validateBuffers(Builtins.arg(args, 1)) orelse return .undef;
        const pos_opt = parsePos(Builtins.arg(args, 2)) orelse return .undef;
        const ent = FsFdTable.getEntry(fd, "writev", false, true) orelse return .undef;
        var total: usize = 0;
        var cur_pos: ?u64 = pos_opt;
        for (items) |item| {
            const src = FsFdTable.extractWritableBytes(item).?;
            const n = FsFdTable.writeBytesAt(ent, src, cur_pos) orelse return .undef;
            total += n;
            if (cur_pos) |p| cur_pos = p + @as(u64, @intCast(n));
        }
        return Builtins.size(total);
    }

    fn extractPathArg(path_v: V) V {
        if (path_v.isStr()) return path_v.read();
        if (comptime feat.binary) {
            if (path_v.isCol() and path_v.asCol().kind == .bytes) {
                return RtHelpers.makeStr(path_v.asCol().data.bytes.?.slice());
            }
        }
        return path_v.read();
    }

    fn mkdtempRemoveSyncThunk(frame: Frame) V {
        defer Builtins.release(frame.args);
        const path_arg = extractPathArg(frame.env[0]);
        const opts = Collection.make(false, &.{
            str("recursive"), boolean(true),
            str("force"),     boolean(true),
        });
        return NodeFs.rmSync(&.{ path_arg, opts });
    }

    fn mkdtempRemoveAsyncThunk(frame: Frame) V {
        if (comptime !feat.async_rt) fail("Promise and async require async runtime");
        return NodeFs.wrapAsync(mkdtempRemoveSyncThunk(frame));
    }

    fn mkdtempDisposableSync(args: []const V) V {
        const dir_path = NodeFsExtra.mkdtempSync(args);
        if (pending != null) {
            dir_path.drop();
            return .undef;
        }
        const remove_fn = Callable.make(mkdtempRemoveSyncThunk, 0, 0, &.{dir_path.read()});
        if (comptime feat.symbol) {
            const disp_sym = SymbolRuntime.makeWellKnown(SymbolRuntime.DISPOSE_ID, "Symbol.dispose");
            return Collection.make(false, &.{
                str("path"),   dir_path,
                str("remove"), remove_fn.read(),
                disp_sym,      remove_fn,
            });
        }
        return Collection.make(false, &.{
            str("path"),   dir_path,
            str("remove"), remove_fn,
        });
    }

    fn fspMkdtempDisposable(args: []const V) V {
        if (comptime !feat.async_rt) fail("Promise and async require async runtime");
        if (!use_arc) fail("fs.promises.mkdtempDisposable requires ARC");
        const dir_path = NodeFsExtra.mkdtempSync(args);
        if (pending != null) {
            dir_path.drop();
            return NodeFs.wrapAsync(.undef);
        }
        const remove_fn = Callable.make(mkdtempRemoveAsyncThunk, 0, 0, &.{dir_path.read()});
        const obj: V = if (comptime feat.symbol) blk: {
            const disp_sym = SymbolRuntime.makeWellKnown(SymbolRuntime.ASYNC_DISPOSE_ID, "Symbol.asyncDispose");
            break :blk Collection.make(false, &.{
                str("path"),   dir_path,
                str("remove"), remove_fn.read(),
                disp_sym,      remove_fn,
            });
        } else Collection.make(false, &.{
            str("path"),   dir_path,
            str("remove"), remove_fn,
        });
        return NodeFs.wrapAsync(obj);
    }

    fn openAsBlob(args: []const V) V {
        if (comptime !feat.async_rt) fail("Promise and async require async runtime");
        if (comptime !feat.binary) fail("fs.openAsBlob requires binary runtime");
        if (!use_arc) fail("fs.openAsBlob requires ARC");
        defer Builtins.release(args);
        const path_v = Builtins.arg(args, 0);
        if (!path_v.isStr()) {
            _ = Flow.throwError("TypeError", "The \"path\" argument must be of type string");
            return NodeFs.wrapAsync(.undef);
        }
        var mime: []u8 = &.{};
        defer if (mime.len > 0) allocator.free(mime);
        const opts_v = Builtins.arg(args, 1);
        if (!opts_v.isUndef() and !opts_v.isNil()) {
            if (!opts_v.isCol() or opts_v.asCol().kind != .object) {
                _ = RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"options\" argument must be of type object");
                return NodeFs.wrapAsync(.undef);
            }
            if (opts_v.asCol().lookup("type")) |slot| {
                if (!slot.*.isUndef()) {
                    if (!slot.*.isStr()) {
                        _ = RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"options.type\" property must be of type string");
                        return NodeFs.wrapAsync(.undef);
                    }
                    mime = BlobBuiltin.normalizeType(slot.asStr().bytes);
                }
            }
        }
        const buf_v = NodeFs.readFileSync(&.{path_v.read()});
        defer buf_v.drop();
        if (pending != null) return NodeFs.wrapAsync(.undef);
        const b = allocator.create(BlobObj) catch @panic("out of memory");
        b.* = .{
            .data = BlobObj.dupeBytes(buf_v.asCol().data.bytes.?.slice()),
            .mime = mime,
            .is_file = false,
            .name = &.{},
            .last_modified = 0,
        };
        mime = &.{};
        return NodeFs.wrapAsync(Collection.makeBlob(b));
    }

    fn makeZeroStats() V {
        const is_f = Callable.make(NodeFs.boolThunk, 0, 0, &.{boolean(false)});
        return Collection.make(false, &.{
            str("size"),           num(0),
            str("mtimeMs"),        num(0),
            str("atimeMs"),        num(0),
            str("ctimeMs"),        num(0),
            str("isFile"),         is_f.read(),
            str("isDirectory"),    is_f.read(),
            str("isSymbolicLink"), is_f,
        });
    }

    fn statOrZero(path_v: V) V {
        const st = NodeFs.statSync(&.{path_v.read()});
        if (pending != null) {
            st.drop();
            Flow.caught().drop();
            return makeZeroStats();
        }
        return st;
    }

    fn statNum(obj: *Collection, key: []const u8) f64 {
        const slot = obj.lookup(key) orelse return 0.0;
        return if (slot.*.isNum()) slot.asNum() else 0.0;
    }

    fn pushListener(arr: *Collection, cb: V) void {
        arr.pushItem(cb);
    }

    fn removeListenerAt(arr: *Collection, idx: usize) void {
        arr.items[idx].drop();
        if (idx + 1 < arr.items.len) {
            std.mem.copyForwards(V, arr.items[idx .. arr.items.len - 1], arr.items[idx + 1 ..]);
        }
        arr.resizeItems(arr.items.len - 1);
    }

    fn stopWatcherAt(idx: usize) void {
        const w = watchers.swapRemove(idx);
        const st = w.asCol();
        if (st.items[4].asBool()) {
            st.items[4] = boolean(false);
            if (comptime feat.async_rt) _ = EventLoop.clearTimer(&.{st.items[3]});
        }
        st.items[2].replace(Collection.make(true, &.{}));
        w.drop();
        if (watchers.items.len == 0) {
            watchers.deinit(allocator);
            watchers = .empty;
        }
    }

    fn findWatcherById(id: u64) ?usize {
        for (watchers.items, 0..) |w, i| {
            if (@as(u64, @intFromFloat(w.asCol().items[5].asNum())) == id) return i;
        }
        return null;
    }

    fn findWatcherByPath(path: []const u8) ?usize {
        for (watchers.items, 0..) |w, i| {
            if (eq(u8, w.asCol().items[0].asStr().bytes, path)) return i;
        }
        return null;
    }

    fn watchFileTick(frame: Frame) V {
        defer Builtins.release(frame.args);
        const st = frame.env[0].asCol();
        if (!st.items[4].asBool()) return .undef;
        const curr = statOrZero(st.items[0]);
        const prev = st.items[1];
        const changed = statNum(curr.asCol(), "size") != statNum(prev.asCol(), "size") or
            statNum(curr.asCol(), "mtimeMs") != statNum(prev.asCol(), "mtimeMs");
        if (!changed) {
            curr.drop();
            return .undef;
        }
        st.items[1] = curr.read();
        defer prev.drop();
        defer curr.drop();
        const list = st.items[2].asCol();
        var snap: std.ArrayList(V) = .empty;
        defer RtHelpers.dropList(&snap);
        for (list.items) |cb| snap.append(allocator, cb.read()) catch @panic("out of memory");
        for (snap.items) |cb| {
            if (pending != null or !st.items[4].asBool()) break;
            cb.asCall().call(&.{ curr.read(), prev.read() }).drop();
        }
        return .undef;
    }

    fn statWatcherRefFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        return frame.receiver.read();
    }

    fn statWatcherCloseFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        if (findWatcherById(@intFromFloat(frame.env[0].asNum()))) |idx| stopWatcherAt(idx);
        return .undef;
    }

    fn makeStatWatcher(id: u64) V {
        const id_v = num(@floatFromInt(id));
        return Collection.make(false, &.{
            str("\x00tag"), str("StatWatcher"),
            str("ref"),     Callable.make(statWatcherRefFn, 0, 0, &.{}),
            str("unref"),   Callable.make(statWatcherRefFn, 0, 0, &.{}),
            str("close"),   Callable.make(statWatcherCloseFn, 0, 0, &.{id_v}),
        });
    }

    fn parseWatchInterval(opts_v: V) ?f64 {
        var interval_ms: f64 = 5007.0;
        if (opts_v.isUndef() or opts_v.isNil()) return interval_ms;
        if (!opts_v.isCol() or opts_v.asCol().kind != .object) {
            _ = RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"options\" argument must be of type object");
            return null;
        }
        if (opts_v.asCol().lookup("interval")) |slot| {
            if (!slot.*.isUndef()) {
                if (!slot.*.isNum()) {
                    _ = RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"options.interval\" property must be of type number");
                    return null;
                }
                if (std.math.isFinite(slot.asNum())) interval_ms = @min(@max(slot.asNum(), 10.0), 2_147_483_647.0);
            }
        }
        return interval_ms;
    }

    fn watchFile(args: []const V) V {
        if (comptime !feat.async_rt) fail("fs.watchFile requires async runtime");
        if (!use_arc) fail("fs.watchFile requires ARC");
        defer Builtins.release(args);
        const path = NodeFs.requirePath(args, 0) orelse return .undef;
        const a1 = Builtins.arg(args, 1);
        const has_opts = !a1.isCall();
        const listener_v = if (has_opts) Builtins.arg(args, 2) else a1;
        if (!listener_v.isCall()) {
            return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"listener\" argument must be of type function");
        }
        const interval_ms = parseWatchInterval(if (has_opts) a1 else .undef) orelse return .undef;
        if (findWatcherByPath(path)) |idx| {
            const existing = watchers.items[idx].asCol();
            pushListener(existing.items[2].asCol(), listener_v.read());
            return makeStatWatcher(@intFromFloat(existing.items[5].asNum()));
        }
        const id = next_watcher_id;
        next_watcher_id += 1;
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
        watchers.append(allocator, st) catch @panic("out of memory");
        return makeStatWatcher(id);
    }

    fn unwatchFile(args: []const V) V {
        defer Builtins.release(args);
        const path = NodeFs.requirePath(args, 0) orelse return .undef;
        const listener_v = Builtins.arg(args, 1);
        if (!listener_v.isUndef() and !listener_v.isCall()) {
            return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"listener\" argument must be of type function");
        }
        var i = watchers.items.len;
        while (i > 0) {
            i -= 1;
            const st = watchers.items[i].asCol();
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

    const FspCtx = struct {
        promise: V,
        enc: ?BufferEncoding = null,
        throw_if_no_entry: bool = true,
        want_bigint: bool = false,
    };

    fn decodeFspUtf8Fast(raw: []const u8) V {
        if (raw.len == 0) return str("");
        if (comptime use_arc) {
            const mem = String.allocInline(raw.len);
            @memcpy(mem.dst, raw);
            const hdr: *String.Header = @ptrFromInt(mem.owner & ~@as(usize, 1));
            if (Builtins.isAscii(mem.dst)) {
                hdr.alloc_len = raw.len | (@as(usize, 1) << String.len_shift);
                return .{ .str = .{ .bytes = mem.dst, .owner = mem.owner } };
            }
            if (std.unicode.utf8ValidateSlice(mem.dst)) {
                hdr.alloc_len = raw.len | (@as(usize, 2) << String.len_shift);
                return .{ .str = .{ .bytes = mem.dst, .owner = mem.owner } };
            }
            (V{ .str = .{ .bytes = mem.dst, .owner = mem.owner } }).drop();
        }
        return BufferBuiltin.decodeBytes(raw, .utf8);
    }

    fn onFspDone(done: *IoPool.DoneJob) void {
        if (comptime !feat.async_rt) return;
        const ctx: *FspCtx = @ptrCast(@alignCast(done.ctx.?));
        const p = ctx.promise;
        const enc = ctx.enc;
        const throw_missing = ctx.throw_if_no_entry;
        const want_bigint = ctx.want_bigint;
        IoPool.work_alloc.destroy(ctx);
        defer p.drop();
        if (done.fs_err) |err| {
            if ((done.kind == .fs_stat or done.kind == .fs_lstat) and !throw_missing and (err == error.FileNotFound or err == error.NotDir)) {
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
                    (if (e == .utf8) decodeFspUtf8Fast(raw) else BufferBuiltin.decodeBytes(raw, e))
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

    fn fspReadFile(args: []const V) V {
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

    fn fspWriteFile(args: []const V) V {
        if (comptime !feat.async_rt) fail("Promise and async require async runtime");
        if (!use_arc) fail("fs.promises.writeFile requires ARC");
        defer Builtins.release(args);
        const path = NodeFs.requirePath(args, 0) orelse return NodeFs.wrapAsync(.undef);
        const opt = Builtins.arg(args, 2);
        const enc_in = NodeFs.encodeInput(Builtins.arg(args, 1), opt) orelse return NodeFs.wrapAsync(.undef);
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

    fn fspStat(args: []const V, comptime follow: bool) V {
        if (comptime !feat.async_rt) fail("Promise and async require async runtime");
        if (!use_arc) fail("fs.promises.stat requires ARC");
        defer Builtins.release(args);
        const path = NodeFs.requirePath(args, 0) orelse return NodeFs.wrapAsync(.undef);
        const opts = NodeFs.parseStatOpts(Builtins.arg(args, 1)) orelse return NodeFs.wrapAsync(.undef);
        const p = Collection.makePromise();
        const ctx = IoPool.work_alloc.create(FspCtx) catch @panic("out of memory");
        ctx.* = .{ .promise = p.read(), .throw_if_no_entry = opts.throw_if_no_entry, .want_bigint = opts.want_bigint };
        IoPool.submit(.{
            .kind = if (follow) .fs_stat else .fs_lstat,
            .path = IoPool.dupeBytes(path),
            .ctx = ctx,
            .on_done = onFspDone,
        });
        return p;
    }

    fn cleanup() void {
        while (watchers.items.len > 0) {
            stopWatcherAt(watchers.items.len - 1);
        }
        watchers.deinit(allocator);
        watchers = .empty;
    }
};
