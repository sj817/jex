// Single-threaded macrotask event loop, O(log N) min-heap timers, immediates and performance.now().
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
const ProcessEvents = _zls.ProcessEvents;
const ProcessExtra = _zls.ProcessExtra;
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
    var wake_state: std.atomic.Value(u32) = .init(0);

    fn wake() void {
        if (wake_state.swap(2, .seq_cst) == 1) global_io.futexWake(u32, &wake_state.raw, 1);
    }
    fn hasFastWakeIo() bool {
        if (comptime feat.http_node) if (HttpClientRuntime.hasActive()) return true;
        if (comptime feat.fetch) if (FetchRuntime.hasActive()) return true;
        if (comptime feat.net) if (NetRuntime.hasActive() or DgramRuntime.hasActive()) return true;
        return false;
    }
    fn waitForWork(max_ns: i64, allow_spin: bool) void {
        var wait_ns = max_ns;
        if (wait_ns <= 0) return;
        if (allow_spin) {
            const spin_ns: i96 = @min(@as(i96, wait_ns), 120 * std.time.ns_per_us);
            const deadline = monotonicNs() + spin_ns;
            while (true) {
                for (0..64) |_| {
                    if (wake_state.load(.acquire) == 2) {
                        _ = wake_state.swap(0, .seq_cst);
                        return;
                    }
                    std.atomic.spinLoopHint();
                }
                const now = monotonicNs();
                if (now >= deadline) {
                    const rem = @as(i96, wait_ns) - (spin_ns + (now - deadline));
                    if (rem <= 0) return;
                    wait_ns = @intCast(rem);
                    break;
                }
            }
        }
        if (wake_state.cmpxchgStrong(0, 1, .seq_cst, .acquire) != null) {
            _ = wake_state.swap(0, .seq_cst);
            return;
        }
        const timeout: std.Io.Timeout = .{ .duration = .{ .raw = .fromNanoseconds(wait_ns), .clock = .awake } };
        global_io.futexWaitTimeout(u32, &wake_state.raw, 1, timeout) catch {};
        _ = wake_state.swap(0, .seq_cst);
    }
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
        if (v == .undef) return 1 * std.time.ns_per_ms;
        const raw = NumberBuiltin.toNumber(v);
        if (!std.math.isFinite(raw) or raw < 1.0 or raw > 2147483647.0) return 1 * std.time.ns_per_ms;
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
            const best = if (r < n and timerLess(timers.items[r], timers.items[l])) r else l;
            if (!timerLess(timers.items[best], timers.items[i])) break;
            heapSwap(i, best);
            i = best;
        }
    }
    fn heapFix(idx: usize) void {
        if (idx > 0 and timerLess(timers.items[idx], timers.items[(idx - 1) / 2])) siftUp(idx) else siftDown(idx);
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
        if (cb != .callable) {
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
            .als_ctx = if (comptime feat.als_diag) AsyncLocalRuntime.capture() else null,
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
        if (TimerHandles.extractHandleId(Builtins.arg(args, 0), "\x00timer_id")) |id| clearTimerById(id);
        return .undef;
    }
    fn setTimerRef(id: u64, refed: bool) void {
        if (findTimerIndex(id)) |idx| {
            const t = &timers.items[idx];
            if (!t.cancelled and t.refed != refed) {
                if (refed) refed_timer_count += 1 else refed_timer_count -= 1;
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
                if (refed) refed_timer_count += 1 else refed_timer_count -= 1;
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
    fn scheduleImmediateRaw(args: []const V, refed: bool) ?u64 {
        if (!use_arc) fail("timers require ARC");
        defer Builtins.release(args);
        const cb = Builtins.arg(args, 0);
        if (cb != .callable) {
            _ = Flow.throwError("TypeError", "Callback must be a function");
            return null;
        }
        const id = next_imm_id;
        next_imm_id += 1;
        const extra = if (args.len > 1) copyArgs(args[1..]) else copyArgs(&.{});
        immediates.append(allocator, .{ .id = id, .callback = cb.read(), .args = extra, .refed = refed, .als_ctx = if (comptime feat.als_diag) AsyncLocalRuntime.capture() else null }) catch @panic("out of memory");
        return id;
    }
    fn scheduleImmediate(args: []const V) V {
        const id = scheduleImmediateRaw(args, true) orelse return .undef;
        return num(@floatFromInt(id));
    }
    fn scheduleImmediateObj(args: []const V) V {
        const id = scheduleImmediateRaw(args, true) orelse return .undef;
        return TimerHandles.makeImmediateObj(id);
    }
    fn clearImmediateById(id: u64) void {
        for (immediates.items) |*im| if (im.id == id and !im.cancelled) {
            im.cancelled = true;
            return;
        };
    }
    fn clearImmediate(args: []const V) V {
        if (!use_arc) fail("timers require ARC");
        defer Builtins.release(args);
        if (TimerHandles.extractHandleId(Builtins.arg(args, 0), "\x00imm_id")) |id| clearImmediateById(id);
        return .undef;
    }
    fn setImmediateRef(id: u64, refed: bool) void {
        for (immediates.items) |*im| if (im.id == id) {
            im.refed = refed;
            if (refed) wake();
            return;
        };
    }
    fn purgeCancelled() void {
        var i: usize = 0;
        while (i < immediates.items.len) {
            if (immediates.items[i].cancelled) immediates.orderedRemove(i).deinit() else i += 1;
        }
    }
    fn pickDueTimer(now: i96) ?usize {
        return if (timers.items.len > 0 and timers.items[0].due_ns <= now) 0 else null;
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
        if (done.can_refresh) stashFiredTimer(done) else done.deinit();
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
            const snap = if (comptime feat.als_diag) if (timers.items[idx].als_ctx) |c| c.retain() else null else null;
            defer allocator.free(call_args);
            defer if (comptime feat.als_diag) AsyncLocalRuntime.dropSnap(snap);
            timers.items[idx].firing = true;
            timers.items[idx].refreshed = false;
            if (timers.items[idx].repeat) {
                timers.items[idx].due_ns = monotonicNs() + timers.items[idx].interval_ns;
                heapFix(idx);
            }
            {
                const prev_ctx = if (comptime feat.als_diag) AsyncLocalRuntime.enter(snap) else null;
                defer if (comptime feat.als_diag) AsyncLocalRuntime.restore(prev_ctx);
                defer cb.drop();
                cb.callable.call(call_args).drop();
            }
            finishTimerFire(timer_id);
            if (process_exiting or pending != null) break;
            Microtasks.drainTick();
        }
        return did_run;
    }
    fn runImmediatesPhase() bool {
        var did_run = false;
        const count = immediates.items.len;
        var ran: usize = 0;
        while (ran < count and !process_exiting and pending == null) : (ran += 1) {
            const item = immediates.orderedRemove(0);
            if (item.cancelled) {
                item.deinit();
                continue;
            }
            did_run = true;
            const cb = item.callback;
            const call_args = item.args;
            const snap = item.als_ctx;
            defer allocator.free(call_args);
            defer if (comptime feat.als_diag) AsyncLocalRuntime.dropSnap(snap);
            {
                const prev_ctx = if (comptime feat.als_diag) AsyncLocalRuntime.enter(snap) else null;
                defer if (comptime feat.als_diag) AsyncLocalRuntime.restore(prev_ctx);
                defer cb.drop();
                cb.callable.call(call_args).drop();
            }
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
    fn hasUnwakedPollWork() bool {
        if (comptime feat.http_node and feat.tls and feat.mbedtls) if (NodeHttpsServer.hasPending()) return true;
        if (comptime feat.streams) if (StreamRuntime.hasActive() or WebStreamRuntime.hasActive()) return true;
        if (comptime feat.ws) if (WebSocketRuntime.hasActive()) return true;
        if (comptime feat.mc) if (MessageChannelRuntime.hasActive() or BroadcastRuntime.hasActive()) return true;
        if (comptime feat.tls) if (TlsRuntime.hasActive() or (if (comptime feat.mbedtls) NodeTlsServer.hasPending() else false)) return true;
        if (comptime feat.test_rt) if (TestRuntime.hasActive()) return true;
        return false;
    }
    fn hasPollingNetworkWork() bool {
        if (hasUnwakedPollWork()) return true;
        if (comptime feat.child_proc) if (ChildProcessRuntime.hasActive()) return true;
        if (comptime feat.cp_ipc) if (NodeCpIpc.hasPending()) return true;
        if (comptime feat.net) if (NetRuntime.hasActive() or DgramRuntime.hasActive() or DnsRuntime.hasActive() or DnsRecordRuntime.hasActive()) return true;
        if (comptime feat.mc) if (WorkerBuiltin.hasActive()) return true;
        if (comptime feat.http2) if (NodeHttp2.hasPending()) return true;
        if (comptime feat.fs_core or feat.fs_async or feat.zlib) if (IoPool.hasActive()) return true;
        return false;
    }
    fn hasNetworkWork() bool {
        if (RtHelpers.hasPendingCalls()) return true;
        if (comptime feat.fetch) if (FetchRuntime.hasActive()) return true;
        if (comptime feat.http_node) if (HttpServerRuntime.hasActive() or HttpClientRuntime.hasActive()) return true;
        return hasPollingNetworkWork();
    }
    fn pollNetwork() bool {
        if (process_exiting) return false;
        var did = RtHelpers.drainPendingCalls();
        if (comptime feat.fetch) did = (!process_exiting and pending == null and FetchRuntime.poll()) or did;
        if (comptime feat.http_node) {
            if (!process_exiting and pending == null and HttpServerRuntime.poll()) did = true;
            if (!process_exiting and pending == null and HttpClientRuntime.poll()) did = true;
            if (comptime feat.tls and feat.mbedtls) did = (!process_exiting and pending == null and NodeHttpsServer.pump()) or did;
        }
        if (comptime feat.child_proc) did = (!process_exiting and pending == null and ChildProcessRuntime.poll()) or did;
        if (comptime feat.cp_ipc) did = (!process_exiting and pending == null and NodeCpIpc.pump()) or did;
        if (comptime feat.streams) {
            if (!process_exiting and pending == null and StreamRuntime.poll()) did = true;
            if (!process_exiting and pending == null and WebStreamRuntime.poll()) did = true;
        }
        if (comptime feat.net) {
            if (!process_exiting and pending == null and NetRuntime.poll()) did = true;
            if (!process_exiting and pending == null and DgramRuntime.poll()) did = true;
            if (!process_exiting and pending == null and DnsRuntime.poll()) did = true;
            if (!process_exiting and pending == null and DnsRecordRuntime.poll()) did = true;
        }
        if (comptime feat.ws) did = (!process_exiting and pending == null and WebSocketRuntime.poll()) or did;
        if (comptime feat.mc) {
            if (!process_exiting and pending == null and WorkerBuiltin.poll()) did = true;
            if (!process_exiting and pending == null and MessageChannelRuntime.poll()) did = true;
        }
        if (comptime feat.tls) {
            if (!process_exiting and pending == null and TlsRuntime.poll()) did = true;
            if (comptime feat.mbedtls) did = (!process_exiting and pending == null and NodeTlsServer.pump()) or did;
        }
        if (comptime feat.http2) did = (!process_exiting and pending == null and NodeHttp2.pump()) or did;
        if (comptime feat.test_rt) did = (!process_exiting and pending == null and TestRuntime.poll()) or did;
        if (comptime feat.fs_core or feat.fs_async or feat.zlib) did = (!process_exiting and pending == null and IoPool.poll()) or did;
        return did;
    }
    fn run() void {
        Microtasks.drainTick();
        var just_did_work = false;
        while (!process_exiting and pending == null) {
            purgeCancelled();
            if (!hasRefedWork()) {
                if (comptime feat.events) if (ProcessEvents.emitBeforeExit(ProcessExtra.exit_code orelse 0)) {
                    if (process_exiting or pending != null) break;
                    Microtasks.drainTick();
                    purgeCancelled();
                    if (hasRefedWork()) continue;
                };
                break;
            }
            if (Microtasks.hasPending()) {
                Microtasks.drainTick();
                just_did_work = true;
                continue;
            }
            if (wake_state.load(.monotonic) != 0) _ = wake_state.swap(0, .seq_cst);
            if (pollNetwork()) {
                if (process_exiting or pending != null) break;
                Microtasks.drainTick();
                just_did_work = true;
                continue;
            }
            const ran_timers = runTimersPhase();
            if (process_exiting or pending != null) break;
            const ran_imms = runImmediatesPhase();
            if (process_exiting or pending != null) break;
            purgeCancelled();
            if (ran_timers or ran_imms or Microtasks.hasPending() or immediates.items.len > 0 or RtHelpers.hasPendingCalls()) {
                just_did_work = true;
                continue;
            }
            if ((comptime feat.http_node) and HttpServerRuntime.hasActive()) {
                just_did_work = false;
                const other_io = (if (comptime feat.http_node) HttpClientRuntime.hasActive() else false) or (if (comptime feat.fetch) FetchRuntime.hasActive() else false) or hasPollingNetworkWork();
                var cap_ms: i32 = if (HttpServerRuntime.hasPendingPipeline()) 0 else if (hasUnwakedPollWork()) 5 else if (other_io) 20 else 50;
                if (nextWaitNs()) |wait_ns| {
                    if (wait_ns <= 0) cap_ms = 0 else {
                        const t_ms: i32 = @intCast(@min(@divTrunc(wait_ns + std.time.ns_per_ms - 1, std.time.ns_per_ms), @as(i96, cap_ms)));
                        cap_ms = t_ms;
                    }
                }
                if (HttpServerRuntime.pollWait(cap_ms)) {
                    if (process_exiting or pending != null) break;
                    Microtasks.drainTick();
                    just_did_work = true;
                    continue;
                }
                continue;
            }
            const allow_spin = just_did_work and hasFastWakeIo();
            just_did_work = false;
            const wait_cap: i96 = if (hasUnwakedPollWork()) 5 * std.time.ns_per_ms else if (hasPollingNetworkWork()) 20 * std.time.ns_per_ms else 50 * std.time.ns_per_ms;
            if (nextWaitNs()) |wait_ns| {
                if (wait_ns > 0) waitForWork(@intCast(@min(wait_ns, wait_cap)), allow_spin);
            } else if (hasNetworkWork()) waitForWork(@intCast(wait_cap), allow_spin);
        }
        cleanup();
        Microtasks.finishAndCleanup();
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
        wake_state.store(0, .seq_cst);
    }
};
