// In-process OS thread Worker execution and parentPort MessagePort bridge (WorkerThread).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const report_memory = _zls.report_memory;
const feat = _zls.feat;
const entry = _zls.entry;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const EventLoop = _zls.EventLoop;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const NetEventList = _zls.NetEventList;
const PromiseBuiltin = _zls.PromiseBuiltin;
const RtHelpers = _zls.RtHelpers;
const V = _zls.V;
const WorkerArgs = _zls.WorkerArgs;
const WorkerBuiltin = _zls.WorkerBuiltin;
const WorkerInProc = _zls.WorkerInProc;
const num = _zls.num;
const runCleanup = _zls.runCleanup;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var argv: []const [:0]const u8 = &.{};
var global_io: std.Io = undefined;
var pending: ?V = null;
var process_exit_code: u8 = 0;
var process_exit_emitted: bool = false;
var process_exiting: bool = false;
// @jex-zls:end

// @jex-rt:begin
pub const WorkerThread = struct {
    const work_alloc = std.heap.smp_allocator;
    const eq = std.mem.eql;
    const ev_names = WorkerBuiltin.ev_names;
    const InProcPort = WorkerInProc.InProcPort;
    const InProcMsg = WorkerInProc.InProcMsg;
    const WorkerState = WorkerBuiltin.WorkerState;

    const PortAct = enum {
        post_message,
        close,
        start,
        ref,
        unref,
        on,
        once,
        off,
        remove_all,
        listener_count,
    };

    var cur_inproc_port: ?*InProcPort = null;
    var parent_listeners: [ev_names.len]NetEventList = @splat(.{});
    var parent_closed: bool = false;
    var parent_refed: bool = true;

    fn meth(code: *const fn (Frame) V, arity: u16, id: u32) V {
        return Callable.make(code, arity, id, &.{});
    }

    fn wakeLoop() void {
        if (comptime @hasDecl(EventLoop, "wake")) {
            EventLoop.wake();
        }
    }

    fn basename(path: []const u8) []const u8 {
        var i = path.len;
        while (i > 0) {
            i -= 1;
            if (path[i] == '/' or path[i] == '\\') {
                return path[i + 1 ..];
            }
        }

        return path;
    }

    fn stripExt(name: []const u8) []const u8 {
        var i = name.len;
        while (i > 0) {
            i -= 1;
            if (name[i] == '.') {
                return name[0..i];
            }
        }
        return name;
    }

    fn sameEntryName(a: []const u8, b: []const u8) bool {
        const ba = basename(a);
        const bb = basename(b);
        if (eq(u8, ba, bb)) {
            return true;
        }
        const sa = stripExt(ba);
        const sb = stripExt(bb);
        return sa.len > 0 and eq(u8, sa, sb);
    }

    pub fn shouldUseInProc(spec: *const WorkerArgs.Spec) bool {
        if (spec.entry_path.len == 0) {
            return true;
        }

        if (eq(u8, spec.entry_path, "__self__")) {
            return true;
        }

        const entry_p = if (comptime @hasDecl(@import("root"), "jex_entry_path"))
            @import("root").jex_entry_path
        else
            "";
        if (entry_p.len > 0 and eq(u8, spec.entry_path, entry_p)) {
            return true;
        }

        if (argv.len > 0) {
            const self_path = argv[0];
            if (eq(u8, spec.entry_path, self_path)) {
                return true;
            }

            if (sameEntryName(spec.entry_path, self_path)) {
                return true;
            }
        }

        if (argv.len > 1) {
            const script_path = argv[1];
            if (eq(u8, spec.entry_path, script_path)) {
                return true;
            }

            if (sameEntryName(spec.entry_path, script_path)) {
                return true;
            }
        }

        if (hasScriptExt(spec.entry_path)) {
            std.Io.Dir.cwd().access(global_io, spec.entry_path, .{}) catch {
                return true;
            };
            return false;
        }

        return false;
    }

    fn hasScriptExt(path: []const u8) bool {
        const exts = [_][]const u8{ ".js", ".cjs", ".mjs", ".ts", ".cts", ".mts" };
        for (exts) |e| {
            if (std.mem.endsWith(u8, path, e)) {
                return true;
            }
        }

        return false;
    }

    pub fn postToWorker(port: *InProcPort, val: V) bool {
        if (port.done.load(.acquire) or port.terminated.load(.acquire)) {
            return false;
        }

        var msg: InProcMsg = .{};
        if (!WorkerInProc.encodeValue(val, &msg)) {
            return false;
        }

        port.to_worker.push(msg);
        return true;
    }

    pub fn postToParent(port: *InProcPort, val: V) bool {
        if (parent_closed or port.terminated.load(.acquire)) {
            return false;
        }

        var msg: InProcMsg = .{};
        if (!WorkerInProc.encodeValue(val, &msg)) {
            return false;
        }

        port.to_parent.push(msg);
        return true;
    }

    fn portOp(comptime act: PortAct) *const fn (Frame) V {
        return &struct {
            fn call(frame: Frame) V {
                defer Builtins.release(frame.args);
                const port = cur_inproc_port orelse return .undef;

                switch (comptime act) {
                    .post_message => {
                        _ = postToParent(port, Builtins.arg(frame.args, 0));
                        return .undef;
                    },
                    .close => {
                        parent_closed = true;
                        wakeLoop();
                        return .undef;
                    },
                    .start => return .undef,
                    .ref, .unref => {
                        parent_refed = (act == .ref);
                        if (!parent_refed) {
                            wakeLoop();
                        }

                        return frame.receiver.read();
                    },
                    .on, .once, .off => return NetEventList.applyMethod(
                        @tagName(act),
                        frame.receiver,
                        frame.args,
                        &ev_names,
                        &parent_listeners,
                    ),
                    .remove_all => {
                        const a0 = Builtins.arg(frame.args, 0);
                        if (a0.isUndef() or a0.isNil()) {
                            NetEventList.clearAll(&parent_listeners);
                        } else if (a0.isStr()) {
                            for (ev_names, 0..) |nm, i| {
                                if (eq(u8, a0.asStr().bytes, nm)) {
                                    parent_listeners[i].clear();
                                }
                            }
                        }

                        return frame.receiver.read();
                    },
                    .listener_count => {
                        const a0 = Builtins.arg(frame.args, 0);
                        if (a0.isStr()) {
                            for (ev_names, 0..) |nm, i| {
                                if (eq(u8, a0.asStr().bytes, nm)) {
                                    return Builtins.size(parent_listeners[i].items.items.len);
                                }
                            }
                        }

                        return num(0);
                    },
                }
            }
        }.call;
    }

    fn makeParentPort() *Collection {
        return Collection.make(false, &.{
            str("\x00tag"),            str("MessagePort"),
            str("postMessage"),        meth(portOp(.post_message), 2, 0x5754_01),
            str("close"),              meth(portOp(.close), 0, 0x5754_02),
            str("start"),              meth(portOp(.start), 0, 0x5754_03),
            str("ref"),                meth(portOp(.ref), 0, 0x5754_04),
            str("unref"),              meth(portOp(.unref), 0, 0x5754_05),
            str("on"),                 meth(portOp(.on), 2, 0x5754_06),
            str("once"),               meth(portOp(.once), 2, 0x5754_07),
            str("addListener"),        meth(portOp(.on), 2, 0x5754_08),
            str("off"),                meth(portOp(.off), 2, 0x5754_09),
            str("removeListener"),     meth(portOp(.off), 2, 0x5754_0a),
            str("removeAllListeners"), meth(portOp(.remove_all), 1, 0x5754_0b),
            str("listenerCount"),      meth(portOp(.listener_count), 1, 0x5754_0c),
        }).asCol();
    }

    fn threadEntry(port: *InProcPort) void {
        allocator = work_alloc;
        pending = null;
        process_exiting = false;
        process_exit_code = 0;
        process_exit_emitted = false;
        cur_inproc_port = port;
        parent_listeners = @splat(.{});
        parent_closed = false;
        parent_refed = true;

        WorkerBuiltin.wl = .{
            .inited = true,
            .is_main = false,
            .cur_tid = port.tid,
            .next_tid = port.tid * 1000 + 1,
            .next_port_id = 2,
            .parent_port = makeParentPort(),
            .worker_data = WorkerInProc.decodeValue(&port.worker_data),
            .name = if (port.name.len > 0)
                work_alloc.dupe(u8, port.name) catch @panic("out of memory")
            else
                &.{},
            .entry = if (port.entry_path.len > 0)
                work_alloc.dupe(u8, port.entry_path) catch @panic("out of memory")
            else
                &.{},
        };
        port.worker_data.deinit();
        port.online.store(true, .release);
        wakeLoop();

        entry().drop();
        if (comptime feat.async_rt) {
            if (!process_exiting and pending == null and !port.terminated.load(.acquire)) {
                EventLoop.run();
            }
        }

        var code: i64 = process_exit_code;
        if (!process_exiting and pending != null) {
            code = 1;
            const err_v = Flow.caught();
            defer err_v.drop();
            const msg_v = if (err_v.isCol())
                err_v.asCol().lookup("message")
            else
                null;
            const txt = if (msg_v != null and msg_v.?.*.isStr())
                msg_v.?.*.asStr().bytes
            else
                "Worker thread error";
            port.to_parent.push(WorkerInProc.makeErrMsg(txt));
        }

        if (port.terminated.load(.acquire)) {
            code = 1;
        }

        NetEventList.clearAll(&parent_listeners);
        if (WorkerBuiltin.wl.parent_port) |c| {
            c.drop();
            WorkerBuiltin.wl.parent_port = null;
        }

        WorkerBuiltin.wl.worker_data.drop();
        WorkerBuiltin.wl.worker_data = .nil;
        WorkerBuiltin.wl.limits.drop();
        WorkerBuiltin.wl.limits = .undef;
        RtHelpers.freeBytes(work_alloc, WorkerBuiltin.wl.name);
        RtHelpers.freeBytes(work_alloc, WorkerBuiltin.wl.entry);
        WorkerBuiltin.wl.name = &.{};
        WorkerBuiltin.wl.entry = &.{};
        cur_inproc_port = null;

        if (comptime report_memory) {
            runCleanup();
        }

        port.exit_code.store(code, .release);
        port.done.store(true, .release);
        port.release();
        wakeLoop();
    }

    pub fn spawnInProc(st: *WorkerState, port: *InProcPort) bool {
        st.inproc_port = port;
        st.inproc_online_emitted = false;
        const th = std.Thread.spawn(
            .{ .stack_size = WorkerInProc.worker_stack_size },
            threadEntry,
            .{port},
        ) catch return false;
        st.inproc_thread = th;
        return true;
    }

    pub fn pollParent(st: *WorkerState, port: *InProcPort) bool {
        var did = false;
        if (!st.inproc_online_emitted and port.online.load(.acquire)) {
            st.inproc_online_emitted = true;
            st.listeners[0].emit(&.{});
            did = true;
        }

        var batch: std.ArrayList(InProcMsg) = .empty;
        defer batch.deinit(work_alloc);
        if (port.to_parent.drain(&batch)) {
            did = true;
            for (batch.items) |*msg| {
                defer msg.deinit();
                if (pending != null) {
                    continue;
                }

                if (msg.kind == .err) {
                    const ev = Flow.makeNamedError("Error", str(msg.err_msg));
                    if (st.listeners[3].items.items.len == 0) {
                        pending = ev;
                    } else {
                        defer ev.drop();
                        st.listeners[3].emit(&.{ev});
                    }
                } else {
                    const val = WorkerInProc.decodeValue(msg);
                    defer val.drop();
                    st.listeners[1].emit(&.{val});
                }
            }
        }

        if (pending == null and port.done.load(.acquire)) {
            if (st.inproc_thread) |th| {
                st.inproc_thread = null;
                th.join();
            }

            st.exit_code = port.exit_code.load(.acquire);
            st.active = false;
            st.listeners[4].emit(&.{num(@floatFromInt(st.exit_code))});

            var proms = st.term_promises;
            st.term_promises = .empty;
            for (proms.items) |pcol| {
                PromiseBuiltin.resolvePromise(pcol, num(@floatFromInt(st.exit_code)));
                pcol.drop();
            }
            proms.deinit(allocator);
            NetEventList.clearAll(&st.listeners);
            port.release();
            st.inproc_port = null;
            did = true;
        }

        return did;
    }

    pub fn pollWorkerSide() bool {
        const port = cur_inproc_port orelse return false;
        var batch: std.ArrayList(InProcMsg) = .empty;
        defer batch.deinit(work_alloc);
        if (!port.to_worker.drain(&batch)) {
            return false;
        }

        for (batch.items) |*msg| {
            defer msg.deinit();
            if (pending != null) {
                continue;
            }

            const val = WorkerInProc.decodeValue(msg);
            defer val.drop();
            parent_listeners[1].emit(&.{val});
        }

        return true;
    }

    pub fn hasActiveWorkerSide() bool {
        const port = cur_inproc_port orelse return false;
        if (port.terminated.load(.acquire) or parent_closed) {
            return false;
        }

        return port.to_worker.ready.load(.acquire) or
            (parent_refed and parent_listeners[1].items.items.len > 0);
    }
};
// @jex-rt:end
