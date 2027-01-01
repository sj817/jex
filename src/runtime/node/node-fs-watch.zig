// Native node:fs watch() and node:fs/promises watch() backed by EventLoop polling.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const BufferBuiltin = _zls.BufferBuiltin;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const EventLoop = _zls.EventLoop;
const Frame = _zls.Frame;
const GeneratorOps = _zls.GeneratorOps;
const NodeFsHigh = _zls.NodeFsHigh;
const NodeFsWatchOps = _zls.NodeFsWatchOps;
const NodePath = _zls.NodePath;
const Pack = _zls.Pack;
const PromiseBuiltin = _zls.PromiseBuiltin;
const RtHelpers = _zls.RtHelpers;
const String = _zls.String;
const V = _zls.V;
const boolean = _zls.boolean;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var global_io: std.Io = undefined;
var pending: ?V = null;
// @jex-zls:end

pub const NodeFsWatch = struct {
    const eq = std.mem.eql;

    const Slot = struct { id: u64, st: *Collection };

    pub var next_id: u64 = 1;
    pub var watchers: std.ArrayList(Slot) = .empty;

    fn findSlot(id: u64) ?usize {
        for (watchers.items, 0..) |slot, i| if (slot.id == id) return i;
        return null;
    }

    fn removeSlot(id: u64) void {
        if (findSlot(id)) |idx| _ = watchers.swapRemove(idx);
        if (watchers.items.len == 0) {
            watchers.deinit(allocator);
            watchers = .empty;
        }
    }

    pub fn pushArr(arr: *Collection, item: V) void {
        arr.pushItem(item);
    }

    pub fn shiftArr(arr: *Collection) ?V {
        if (arr.items.len == 0) return null;
        const item = arr.items[0];
        std.mem.copyForwards(V, arr.items[0 .. arr.items.len - 1], arr.items[1..]);
        arr.resizeItems(arr.items.len - 1);
        return item;
    }

    pub fn drainWaiters(waiters: *Collection, err_opt: ?V) void {
        if (waiters.items.len == 0) return;
        const old = waiters.takeItems();
        defer allocator.free(old);
        for (old) |w| {
            if (err_opt) |e| {
                PromiseBuiltin.rejectPromise(w.asCol(), e.read());
            } else {
                PromiseBuiltin.resolvePromise(w.asCol(), GeneratorOps.makeIterResult(.undef, true));
            }
            w.drop();
        }
    }

    pub fn formatStatSig(st: anytype) V {
        const txt = std.fmt.allocPrint(
            allocator,
            "{d}:{d}:{d}",
            .{ st.mtime.nanoseconds, st.ctime.nanoseconds, st.size },
        ) catch @panic("out of memory");
        return String.adopt(txt);
    }

    fn snapshotDirRecursive(root_path: []const u8, rel_prefix: []const u8, pack: *Pack, depth: usize) bool {
        if (depth > 64) return true;

        const SubDir = struct { name: []u8, rel: []u8 };
        var subdirs: std.ArrayList(SubDir) = .empty;
        defer {
            for (subdirs.items) |sd| {
                allocator.free(sd.name);
                allocator.free(sd.rel);
            }
            subdirs.deinit(allocator);
        }
        const sep: []const u8 = if (NodePath.native_win) "\\" else "/";
        {
            var dir = std.Io.Dir.cwd().openDir(
                global_io,
                root_path,
                .{ .iterate = true },
            ) catch return depth > 0;
            defer dir.close(global_io);
            var it = dir.iterate();
            while (it.next(global_io) catch null) |item| {
                const st = dir.statFile(global_io, item.name, .{ .follow_symlinks = false }) catch continue;
                const rel = if (rel_prefix.len == 0)
                    allocator.dupe(u8, item.name) catch @panic("out of memory")
                else
                    std.mem.concat(
                        allocator,
                        u8,
                        &.{ rel_prefix, sep, item.name },
                    ) catch @panic("out of memory");
                if (st.kind == .directory) {
                    pack.add(RtHelpers.makeStr(rel));
                    pack.add(str("dir"));
                    subdirs.append(allocator, .{
                        .name = allocator.dupe(u8, item.name) catch @panic("out of memory"),
                        .rel = rel,
                    }) catch @panic("out of memory");
                } else {
                    pack.add(String.adopt(rel));
                    pack.add(formatStatSig(st));
                }
            }
        }

        for (subdirs.items) |sd| {
            const child_path = NodeFsHigh.joinChildPath(root_path, sd.name, sep[0]);
            defer allocator.free(child_path);
            _ = snapshotDirRecursive(child_path, sd.rel, pack, depth + 1);
        }
        return true;
    }

    pub fn snapshotDir(path: []const u8, recursive: bool) ?V {
        if (recursive) {
            var pack: Pack = .{};
            defer pack.free();
            if (!snapshotDirRecursive(path, "", &pack, 0)) {
                Builtins.release(pack.values.items);
                return null;
            }
            return Collection.make(true, pack.values.items);
        }
        var dir = std.Io.Dir.cwd().openDir(global_io, path, .{ .iterate = true }) catch return null;
        defer dir.close(global_io);
        var pack: Pack = .{};
        defer pack.free();
        var it = dir.iterate();
        while (it.next(global_io) catch null) |item| {
            const st = dir.statFile(global_io, item.name, .{ .follow_symlinks = false }) catch continue;
            pack.add(RtHelpers.makeStr(item.name));
            pack.add(formatStatSig(st));
        }
        return Collection.make(true, pack.values.items);
    }

    fn lookupSnap(snap: *const Collection, name: []const u8) ?[]const u8 {
        var i: usize = 0;
        while (i + 1 < snap.items.len) : (i += 2) {
            if (eq(u8, snap.items[i].asStr().bytes, name)) {
                return snap.items[i + 1].asStr().bytes;
            }
        }
        return null;
    }

    fn makeNameVal(name: []const u8, as_buf: bool) V {
        if (comptime feat.binary) {
            if (as_buf) {
                return BufferBuiltin.makeFromRaw(
                    allocator.dupe(u8, name) catch @panic("out of memory"),
                    true,
                );
            }
        }
        return RtHelpers.makeStr(name);
    }

    pub fn makeAbortErr(reason: V) V {
        const err_v = if (!reason.isUndef())
            Collection.make(
                false,
                &.{
                    str("name"),
                    str("AbortError"),
                    str("message"),
                    str("The operation was aborted"),
                    str("code"),
                    str("ABORT_ERR"),
                    str("cause"),
                    reason,
                },
            )
        else
            Collection.make(
                false,
                &.{
                    str("name"),
                    str("AbortError"),
                    str("message"),
                    str("The operation was aborted"),
                    str("code"),
                    str("ABORT_ERR"),
                },
            );
        err_v.asCol().is_error = true;
        return err_v;
    }

    fn removeTripleAt(list: *Collection, i: usize) void {
        list.items[i].drop();
        list.items[i + 1].drop();
        std.mem.copyForwards(V, list.items[i .. list.items.len - 3], list.items[i + 3 ..]);
        list.resizeItems(list.items.len - 3);
    }

    fn emitSyncListeners(st: *Collection, ev_name: []const u8, a0: ?V, a1: ?V) void {
        const list = st.items[7].asCol();
        var snap: std.ArrayList(V) = .empty;
        defer RtHelpers.dropList(&snap);
        var i: usize = 0;
        while (i + 2 < list.items.len) {
            if (eq(u8, list.items[i].asStr().bytes, ev_name)) {
                snap.append(allocator, list.items[i + 1].read()) catch @panic("out of memory");
                if (list.items[i + 2].asBool()) {
                    removeTripleAt(list, i);
                    continue;
                }
            }
            i += 3;
        }
        for (snap.items) |cb| {
            if (pending != null) break;
            if (a0 != null and a1 != null) {
                cb.asCall().call(&.{ a0.?.read(), a1.?.read() }).drop();
            } else {
                cb.asCall().call(&.{}).drop();
            }
        }
    }

    fn deliverEvent(st: *Collection, ev_type: []const u8, fname: []const u8) void {
        if (st.items[4].asBool()) return;
        const ev_v = str(ev_type);
        const fn_v = makeNameVal(fname, st.items[12].asBool());
        defer fn_v.drop();
        if (!st.items[6].asBool()) return emitSyncListeners(st, "change", ev_v, fn_v);
        const obj = Collection.make(false, &.{ str("eventType"), ev_v, str("filename"), fn_v.read() });
        if (shiftArr(st.items[9].asCol())) |p_v| {
            defer p_v.drop();
            PromiseBuiltin.resolvePromise(p_v.asCol(), GeneratorOps.makeIterResult(obj, false));
        } else pushArr(st.items[8].asCol(), obj);
    }

    pub fn pollStep(frame: Frame) V {
        defer Builtins.release(frame.args);
        const st = frame.env[0].asCol();
        const guard = st.read();
        defer guard.drop();
        if (st.items[4].asBool()) return .undef;
        const path = st.items[0].asStr().bytes;
        if (!st.items[1].asBool()) {
            const base = NodePath.parseParts(path, NodePath.native_win).base;
            const fname = if (base.len > 0) base else path;
            if (std.Io.Dir.cwd().statFile(global_io, path, .{})) |fst| {
                const next_sig = formatStatSig(fst);
                if (st.items[2].isUndef()) {
                    st.items[2].replace(next_sig);
                    deliverEvent(st, "rename", fname);
                } else if (!eq(u8, st.items[2].asStr().bytes, next_sig.asStr().bytes)) {
                    st.items[2].replace(next_sig);
                    deliverEvent(st, "change", fname);
                } else next_sig.drop();
            } else |_| {
                if (!st.items[2].isUndef()) {
                    st.items[2].replace(.undef);
                    deliverEvent(st, "rename", fname);
                }
            }
            return .undef;
        }
        const next_v = snapshotDir(path, st.items[15].asBool()) orelse return .undef;
        const old_v = st.items[3];
        st.items[3] = next_v;

        defer old_v.drop();
        if (!old_v.isCol()) return .undef;
        const next_c = next_v.asCol();
        const old_c = old_v.asCol();
        var i: usize = 0;
        while (i + 1 < next_c.items.len and !st.items[4].asBool()) : (i += 2) {
            const nm = next_c.items[i].asStr().bytes;
            if (lookupSnap(old_c, nm)) |prev| {
                if (!eq(u8, prev, next_c.items[i + 1].asStr().bytes)) {
                    deliverEvent(st, "change", nm);
                }
            } else deliverEvent(st, "rename", nm);
        }
        i = 0;

        while (i + 1 < old_c.items.len and !st.items[4].asBool()) : (i += 2) {
            const nm = old_c.items[i].asStr().bytes;
            if (lookupSnap(next_c, nm) == null) deliverEvent(st, "rename", nm);
        }
        return .undef;
    }

    fn closeSyncById(id: u64) void {
        const idx = findSlot(id) orelse return;
        const st = watchers.items[idx].st;
        const guard = st.read();
        defer guard.drop();
        removeSlot(id);
        if (st.items[4].asBool()) return;
        st.items[4] = boolean(true);
        _ = EventLoop.clearTimer(&.{st.items[5]});
        if (comptime feat.events) {
            if (st.items[13].isCol() and st.items[13].asCol().kind == .abort_signal and
                st.items[14].isCall())
            {
                st.items[13].asCol().data.abort_signal.?.removeListener("abort", st.items[14]);
            }
        }
        st.items[13].replace(.undef);
        st.items[14].replace(.undef);
        emitSyncListeners(st, "close", null, null);
        st.items[7].replace(Collection.make(true, &.{}));
        st.items[2].replace(.undef);
        st.items[3].replace(.undef);
    }

    pub fn onAbortSync(frame: Frame) V {
        defer Builtins.release(frame.args);
        closeSyncById(@intFromFloat(frame.env[0].asNum()));
        return .undef;
    }

    fn syncOnMethod(frame: Frame, once: bool) V {
        defer Builtins.release(frame.args);
        const cb = Builtins.arg(frame.args, 1);
        if (!cb.isCall()) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"listener\" argument must be of type function",
            );
        }
        if (findSlot(@intFromFloat(frame.env[0].asNum()))) |idx| {
            const st = watchers.items[idx].st;
            if (!st.items[4].asBool()) {
                const list = st.items[7].asCol();
                const len = list.items.len;
                list.resizeItems(len + 3);
                list.items[len] = String.adopt(RtHelpers.toWebString(Builtins.arg(frame.args, 0)));
                list.items[len + 1] = cb.read();
                list.items[len + 2] = boolean(once);
            }
        }
        return frame.receiver.read();
    }

    pub fn syncOnFn(frame: Frame) V {
        return syncOnMethod(frame, false);
    }

    pub fn syncOnceFn(frame: Frame) V {
        return syncOnMethod(frame, true);
    }

    pub fn syncOffFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const cb = Builtins.arg(frame.args, 1);
        if (!cb.isCall()) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"listener\" argument must be of type function",
            );
        }
        if (findSlot(@intFromFloat(frame.env[0].asNum()))) |idx| {
            const list = watchers.items[idx].st.items[7].asCol();
            const ev_s = RtHelpers.toWebString(Builtins.arg(frame.args, 0));
            defer allocator.free(ev_s);
            var i = list.items.len;
            while (i >= 3) {
                i -= 3;
                if (eq(u8, list.items[i].asStr().bytes, ev_s) and V.same(list.items[i + 1], cb)) {
                    removeTripleAt(list, i);
                    break;
                }
            }
        }
        return frame.receiver.read();
    }

    pub fn syncCloseFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        closeSyncById(@intFromFloat(frame.env[0].asNum()));
        return .undef;
    }

    pub fn syncRefFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        return frame.receiver.read();
    }

    pub const ParsedOpts = struct {
        as_buf: bool = false,
        recursive: bool = false,
        sig_col: ?*Collection = null,
        aborted: bool = false,
        reason: V = .undef,
    };

    const parseOpts = NodeFsWatchOps.parseOpts;
    const makeState = NodeFsWatchOps.makeState;
    const makeWatcherObj = NodeFsWatchOps.makeWatcherObj;
    const watchSync = NodeFsWatchOps.watchSync;
    const selfAsyncIter = NodeFsWatchOps.selfAsyncIter;
    const makeAsyncIterObj = NodeFsWatchOps.makeAsyncIterObj;
    const onAbortPromise = NodeFsWatchOps.onAbortPromise;
    const promiseNext = NodeFsWatchOps.promiseNext;
    const promiseReturn = NodeFsWatchOps.promiseReturn;
    const watchPromise = NodeFsWatchOps.watchPromise;
};
