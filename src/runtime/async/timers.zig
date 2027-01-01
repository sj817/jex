// Single-threaded macrotask event loop, O(log N) min-heap timers, immediates and performance.now().
// @jex-rt:begin
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const AsyncCtxSnapshot = _zls.AsyncCtxSnapshot;
const AsyncLocalRuntime = _zls.AsyncLocalRuntime;
const BroadcastRuntime = _zls.BroadcastRuntime;
const Builtins = _zls.Builtins;
const ChildProcessRuntime = _zls.ChildProcessRuntime;
const DgramRuntime = _zls.DgramRuntime;
const DiagChannelRuntime = _zls.DiagChannelRuntime;
const DnsRecordRuntime = _zls.DnsRecordRuntime;
const DnsRuntime = _zls.DnsRuntime;
const EventLoopPoll = _zls.EventLoopPoll;
const FetchRuntime = _zls.FetchRuntime;
const Flow = _zls.Flow;
const HttpClientRuntime = _zls.HttpClientRuntime;
const HttpServerRuntime = _zls.HttpServerRuntime;
const IoPool = _zls.IoPool;
const MessageChannelRuntime = _zls.MessageChannelRuntime;
const Microtasks = _zls.Microtasks;
const NetRuntime = _zls.NetRuntime;
const NodeCpIpc = _zls.NodeCpIpc;
const NodeDnsExtra = _zls.NodeDnsExtra;
const NodeHttp2 = _zls.NodeHttp2;
const NodeHttpsServer = _zls.NodeHttpsServer;
const NodeTestMock = _zls.NodeTestMock;
const NodeTestPro = _zls.NodeTestPro;
const NodeTlsServer = _zls.NodeTlsServer;
const NumberBuiltin = _zls.NumberBuiltin;
const PerfEntries = _zls.PerfEntries;
const ReadlineRuntime = _zls.ReadlineRuntime;
const RtHelpers = _zls.RtHelpers;
const StreamRuntime = _zls.StreamRuntime;
const TestRuntime = _zls.TestRuntime;
const TimerHandles = _zls.TimerHandles;
const TlsRuntime = _zls.TlsRuntime;
const V = _zls.V;
const WebGlobals = _zls.WebGlobals;
const WebSocketRuntime = _zls.WebSocketRuntime;
const WebStreamRuntime = _zls.WebStreamRuntime;
const WorkerBuiltin = _zls.WorkerBuiltin;
const fail = _zls.fail;
const num = _zls.num;
var allocator: std.mem.Allocator = undefined;
var global_io: std.Io = undefined;
var pending: ?V = null;
var process_exiting: bool = false;
// @jex-zls:end
pub const EventLoop = struct {
    const max_fired_cache: usize = 1;

    const TimerEntry = struct {
        id: u64,
        callback: V,
        args: []V,
        due_ns: i96,
        interval_ns: i96,
        repeat: bool,
        refed: bool = true,
        can_refresh: bool = false,
        firing: bool = false,
        refreshed: bool = false,
        cancelled: bool = false,
        als_ctx: ?*AsyncCtxSnapshot = null,

        fn deinit(self: TimerEntry) void {
            self.callback.drop();
            Builtins.release(self.args);
            allocator.free(self.args);
            if (comptime feat.als_diag) AsyncLocalRuntime.dropSnap(self.als_ctx);
        }
    };

    const ImmediateEntry = struct {
        id: u64,
        callback: V,
        args: []V,
        refed: bool = true,
        cancelled: bool = false,
        als_ctx: ?*AsyncCtxSnapshot = null,

        fn deinit(self: ImmediateEntry) void {
            self.callback.drop();
            Builtins.release(self.args);
            allocator.free(self.args);
            if (comptime feat.als_diag) AsyncLocalRuntime.dropSnap(self.als_ctx);
        }
    };

    var start_ns: i96 = 0;
    var next_timer_id: u64 = 1;
    var next_imm_id: u64 = 1;
    var timers: std.ArrayList(TimerEntry) = .empty;
    var id_to_idx: std.AutoHashMapUnmanaged(u64, usize) = .empty;
    var refed_timer_count: usize = 0;
    var fired_timers: std.ArrayList(TimerEntry) = .empty;
    var immediates: std.ArrayList(ImmediateEntry) = .empty;
    // 0 = idle, 1 = waiting in futexWaitTimeout, 2 = wake pending
    fn initClock() void {
        start_ns = monotonicNs();
    }

    fn monotonicNs() i96 {
        return std.Io.Clock.awake.now(global_io).nanoseconds;
    }

    fn performanceNow(args: []const V) V {
        defer Builtins.release(args);
        return num(@as(f64, @floatFromInt(monotonicNs() - start_ns)) / 1_000_000.0);
    }

    fn normalizeDelayNs(v: V) i96 {
        if (v.isUndef()) return 1 * std.time.ns_per_ms;
        const raw = NumberBuiltin.toNumber(v);
        if (!std.math.isFinite(raw) or raw < 1.0 or raw > 2147483647.0) {
            return 1 * std.time.ns_per_ms;
        }

        return @as(i96, @as(i64, @intFromFloat(@trunc(raw)))) * std.time.ns_per_ms;
    }

    fn copyArgs(slice: []const V) []V {
        const out = allocator.alloc(V, slice.len) catch @panic("out of memory");
        for (slice, 0..) |v, i| out[i] = v.read();
        return out;
    }

    fn timerLess(a: TimerEntry, b: TimerEntry) bool {
        return a.due_ns < b.due_ns or (a.due_ns == b.due_ns and a.id < b.id);
    }

    fn heapSwap(a: usize, b: usize) void {
        std.mem.swap(TimerEntry, &timers.items[a], &timers.items[b]);
        id_to_idx.putAssumeCapacity(timers.items[a].id, a);
        id_to_idx.putAssumeCapacity(timers.items[b].id, b);
    }

    fn siftUp(start: usize) void {
        var i = start;
        while (i > 0) {
            const p = (i - 1) / 2;
            if (!timerLess(timers.items[i], timers.items[p])) break;
            heapSwap(i, p);
            i = p;
        }
    }

    fn siftDown(start: usize) void {
        var i = start;
        const n = timers.items.len;
        while (true) {
            const l = i * 2 + 1;
            if (l >= n) break;
            const r = l + 1;
            const best = if (r < n and timerLess(timers.items[r], timers.items[l]))
                r
            else
                l;
            if (!timerLess(timers.items[best], timers.items[i])) break;
            heapSwap(i, best);
            i = best;
        }
    }

    fn heapFix(idx: usize) void {
        if (idx > 0 and timerLess(timers.items[idx], timers.items[(idx - 1) / 2])) {
            siftUp(idx);
        } else {
            siftDown(idx);
        }
    }

    fn heapPush(item: TimerEntry) void {
        const idx = timers.items.len;
        id_to_idx.ensureUnusedCapacity(allocator, 1) catch @panic("out of memory");
        timers.append(allocator, item) catch @panic("out of memory");
        id_to_idx.putAssumeCapacity(item.id, idx);
        if (item.refed and !item.cancelled) refed_timer_count += 1;
        siftUp(idx);
    }

    fn heapRemove(idx: usize) TimerEntry {
        const removed = timers.items[idx];
        if (removed.refed and !removed.cancelled) refed_timer_count -= 1;
        _ = id_to_idx.remove(removed.id);
        const last = timers.pop().?;
        if (idx < timers.items.len) {
            timers.items[idx] = last;
            id_to_idx.putAssumeCapacity(last.id, idx);
            heapFix(idx);
        }

        return removed;
    }

    fn findTimerIndex(id: u64) ?usize {
        return id_to_idx.get(id);
    }

    fn findFiredIndex(id: u64) ?usize {
        for (fired_timers.items, 0..) |t, i| if (t.id == id) return i;
        return null;
    }

    fn stashFiredTimer(item: TimerEntry) void {
        if (fired_timers.items.len >= max_fired_cache) fired_timers.orderedRemove(0).deinit();
        fired_timers.append(allocator, item) catch @panic("out of memory");
    }

    fn scheduleTimerRaw(args: []const V, repeat: bool, refed: bool, can_refresh: bool) ?u64 {
        if (!use_arc) fail("timers require ARC");
        defer Builtins.release(args);
        const cb = Builtins.arg(args, 0);
        if (!cb.isCall()) {
            _ = Flow.throwError("TypeError", "Callback must be a function");
            return null;
        }

        const delay_ns = normalizeDelayNs(Builtins.arg(args, 1));
        const id = next_timer_id;
        next_timer_id += 1;
        const extra = if (args.len > 2) copyArgs(args[2..]) else copyArgs(&.{});
        heapPush(.{
            .id = id,
            .callback = cb.read(),
            .args = extra,
            .due_ns = monotonicNs() + delay_ns,
            .interval_ns = delay_ns,
            .repeat = repeat,
            .refed = refed,
            .can_refresh = can_refresh,
            .als_ctx = if (comptime feat.als_diag)
                AsyncLocalRuntime.capture()
            else
                null,
        });
        return id;
    }

    fn scheduleTimer(args: []const V, repeat: bool) V {
        const id = scheduleTimerRaw(args, repeat, true, false) orelse return .undef;
        return num(@floatFromInt(id));
    }

    fn scheduleTimerObj(args: []const V, repeat: bool) V {
        const id = scheduleTimerRaw(args, repeat, true, true) orelse return .undef;
        return TimerHandles.makeTimeoutObj(id);
    }

    fn clearTimerById(id: u64) void {
        if (findTimerIndex(id)) |idx| {
            const t = &timers.items[idx];
            if (t.firing) {
                if (!t.cancelled) {
                    if (t.refed) refed_timer_count -= 1;
                    t.cancelled = true;
                }
            } else heapRemove(idx).deinit();
            return;
        }

        if (findFiredIndex(id)) |fidx| fired_timers.orderedRemove(fidx).deinit();
    }

    fn clearTimer(args: []const V) V {
        if (!use_arc) fail("timers require ARC");
        defer Builtins.release(args);
        if (TimerHandles.extractHandleId(Builtins.arg(args, 0), "\x00timer_id")) |id| {
            clearTimerById(id);
        }

        return .undef;
    }

    fn setTimerRef(id: u64, refed: bool) void {
        if (findTimerIndex(id)) |idx| {
            const t = &timers.items[idx];
            if (!t.cancelled and t.refed != refed) {
                if (refed) {
                    refed_timer_count += 1;
                } else {
                    refed_timer_count -= 1;
                }
            }

            t.refed = refed;
            if (refed) wake();
            return;
        }

        if (findFiredIndex(id)) |fidx| fired_timers.items[fidx].refed = refed;
    }

    fn refreshTimer(id: u64, refed: bool) void {
        if (findTimerIndex(id)) |idx| {
            const t = &timers.items[idx];
            if (t.cancelled) return;
            if (t.refed != refed) {
                if (refed) {
                    refed_timer_count += 1;
                } else {
                    refed_timer_count -= 1;
                }
            }

            t.due_ns = monotonicNs() + t.interval_ns;
            t.refed = refed;
            if (t.firing) t.refreshed = true;
            heapFix(idx);
            wake();
            return;
        }

        if (findFiredIndex(id)) |fidx| {
            var item = fired_timers.orderedRemove(fidx);
            item.due_ns = monotonicNs() + item.interval_ns;
            item.refed = refed;
            item.firing = false;
            item.refreshed = false;
            item.cancelled = false;
            heapPush(item);
            wake();
        }
    }

    fn pickDueTimer(now: i96) ?usize {
        if (timers.items.len > 0 and timers.items[0].due_ns <= now) return 0;
        return null;
    }

    fn finishTimerFire(timer_id: u64) void {
        const idx = findTimerIndex(timer_id) orelse return;
        const t = &timers.items[idx];
        t.firing = false;
        if (t.cancelled) {
            heapRemove(idx).deinit();
            return;
        }

        if (t.repeat or t.refreshed) {
            t.refreshed = false;
            return;
        }

        const done = heapRemove(idx);
        if (done.can_refresh) {
            stashFiredTimer(done);
        } else {
            done.deinit();
        }
    }

    fn runTimersPhase() bool {
        var did_run = false;
        const now = monotonicNs();
        while (!process_exiting and pending == null) {
            const idx = pickDueTimer(now) orelse break;
            did_run = true;
            const timer_id = timers.items[idx].id;
            const cb = timers.items[idx].callback.read();
            const call_args = copyArgs(timers.items[idx].args);
            const snap = if (comptime feat.als_diag) blk: {
                if (timers.items[idx].als_ctx) |c| break :blk c.retain();
                break :blk null;
            } else null;
            defer allocator.free(call_args);
            defer if (comptime feat.als_diag) AsyncLocalRuntime.dropSnap(snap);
            timers.items[idx].firing = true;
            timers.items[idx].refreshed = false;
            if (timers.items[idx].repeat) {
                timers.items[idx].due_ns = monotonicNs() + timers.items[idx].interval_ns;
                heapFix(idx);
            }

            {
                const prev_ctx = if (comptime feat.als_diag)
                    AsyncLocalRuntime.enter(snap)
                else
                    null;
                defer if (comptime feat.als_diag) AsyncLocalRuntime.restore(prev_ctx);
                defer cb.drop();
                cb.asCall().call(call_args).drop();
            }

            finishTimerFire(timer_id);
            if (process_exiting or pending != null) break;
            Microtasks.drainTick();
        }

        return did_run;
    }

    fn nextWaitNs() ?i96 {
        if (timers.items.len == 0) return null;
        const diff = timers.items[0].due_ns - monotonicNs();
        return if (diff > 0) diff else 0;
    }

    fn hasRefedTimers() bool {
        return refed_timer_count > 0;
    }

    fn hasRefedImmediates() bool {
        for (immediates.items) |im| if (!im.cancelled and im.refed) return true;
        return false;
    }

    fn hasRefedWork() bool {
        return hasRefedTimers() or hasRefedImmediates() or Microtasks.hasPending() or hasNetworkWork();
    }

    fn cleanup() void {
        if (comptime feat.fs_core or feat.fs_async or feat.zlib) IoPool.cleanup();
        PerfEntries.cleanup();
        RtHelpers.cleanupPendingCalls();
        if (comptime feat.fetch) FetchRuntime.cleanup();
        if (comptime feat.http_node) {
            HttpServerRuntime.cleanup();
            HttpClientRuntime.cleanup();
            if (comptime feat.tls and feat.mbedtls) NodeHttpsServer.cleanup();
        }

        if (comptime feat.child_proc) ChildProcessRuntime.cleanup();
        if (comptime feat.cp_ipc) NodeCpIpc.cleanup();
        if (comptime feat.streams) {
            StreamRuntime.cleanup();
            ReadlineRuntime.cleanup();
            WebStreamRuntime.cleanup();
        }

        if (comptime feat.net) {
            NetRuntime.cleanup();
            DgramRuntime.cleanup();
            DnsRuntime.cleanup();
            DnsRecordRuntime.cleanup();
            NodeDnsExtra.cleanup();
        }

        if (comptime feat.ws) WebSocketRuntime.cleanup();
        if (comptime feat.mc) {
            WorkerBuiltin.cleanup();
            MessageChannelRuntime.cleanup();
            BroadcastRuntime.cleanup();
        }

        if (comptime feat.tls) {
            TlsRuntime.cleanup();
            if (comptime feat.mbedtls) NodeTlsServer.cleanup();
        }

        if (comptime feat.http2) NodeHttp2.cleanup();
        if (comptime feat.test_rt) {
            TestRuntime.cleanup();
            NodeTestMock.cleanup();
            NodeTestPro.cleanup();
        }

        if (comptime feat.als_diag) {
            DiagChannelRuntime.cleanup();
            AsyncLocalRuntime.cleanup();
        }

        if (comptime feat.util_web) WebGlobals.cleanupConsoleTimers();
        for (timers.items) |t| t.deinit();
        timers.deinit(allocator);
        timers = .empty;
        id_to_idx.deinit(allocator);
        id_to_idx = .empty;
        refed_timer_count = 0;
        for (fired_timers.items) |t| t.deinit();
        fired_timers.deinit(allocator);
        fired_timers = .empty;
        for (immediates.items) |im| im.deinit();
        immediates.deinit(allocator);
        immediates = .empty;
        TimerHandles.cleanup();
        EventLoopPoll.wake_state.store(0, .seq_cst);
    }

    pub const wake = EventLoopPoll.wake;
    pub const hasFastWakeIo = EventLoopPoll.hasFastWakeIo;
    pub const waitForWork = EventLoopPoll.waitForWork;
    pub const hasUnwakedPollWork = EventLoopPoll.hasUnwakedPollWork;
    pub const hasPollingNetworkWork = EventLoopPoll.hasPollingNetworkWork;
    pub const hasNetworkWork = EventLoopPoll.hasNetworkWork;
    pub const pollNetwork = EventLoopPoll.pollNetwork;
    pub const run = EventLoopPoll.run;
    pub const scheduleImmediateRaw = EventLoopPoll.scheduleImmediateRaw;
    pub const scheduleImmediate = EventLoopPoll.scheduleImmediate;
    pub const scheduleImmediateObj = EventLoopPoll.scheduleImmediateObj;
    pub const clearImmediateById = EventLoopPoll.clearImmediateById;
    pub const clearImmediate = EventLoopPoll.clearImmediate;
    pub const setImmediateRef = EventLoopPoll.setImmediateRef;
    pub const purgeCancelled = EventLoopPoll.purgeCancelled;
    pub const runImmediatesPhase = EventLoopPoll.runImmediatesPhase;
};
// @jex-rt:end
